#!/usr/bin/env bats
# Invariants of the code repository, checked on the tracked files of this checkout.

load helpers/common

setup() {
  sandbox
}

# The standing text among the paths on stdin, one per line: every file of roles/ and each
# CLAUDE.md, in any directory.
standing_text() {
  grep -E '^roles/|(^|/)CLAUDE\.md$'
}

# Name each line of the files that holds a task id (but T0, the load check's task), a hand-off id or
# a date, once for each of the three it holds, and fail when there is one; a placeholder such as
# T<n> holds no digit, so it is none: stale_names <file>...
stale_names() {
  awk '
    function name(what) {
      print FILENAME " names " what " on line " FNR ", which goes stale there: " $0
      found = 1
    }
    /(^|[^A-Za-z0-9_])T(0[0-9]+|[1-9][0-9]*)([^A-Za-z0-9_]|$)/ { name("a task") }
    /(^|[^A-Za-z0-9_])H[0-9]+([^A-Za-z0-9_]|$)/ { name("a hand-off") }
    /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ { name("a date") }
    END { if (found) exit 1 }' "$@"
}

@test "no em dash in tracked Markdown or templates" {
  local files hits
  # The browser toolkit's Vercel rules are vendored byte for byte from upstream and held by their
  # hash in tests/toolkits/browser.test.mjs, so they keep their em dashes and no other path is left
  # out.
  files=$(git -C "${REPO_ROOT:?}" ls-files -z -- '*.md' 'templates/**' |
    tr '\0' '\n' | grep -vxF 'toolkits/browser/skills/ui-check/rules/web-interface-guidelines/command.md' || true)
  [[ -n $files ]]
  hits=$(cd "$REPO_ROOT" && xargs -d '\n' grep -n $'—' -- <<<"$files" || true)
  assert_equal "$hits" ""
}

@test "LAYOUT.md's Layout section is a list with one thing per line, alphabetical within each list" {
  grep -qx '## Layout' "$REPO_ROOT/LAYOUT.md"
  run -0 "$REPO_ROOT/tests/layout-lines" "$REPO_ROOT/LAYOUT.md"
  assert_equal "$output" ""
}

# Every session of this repository loads CLAUDE.md whole before it reads its task, so its size is
# held: a lookup lives in LAYOUT.md, tests/README.md or a header, behind a pointer.
@test "CLAUDE.md is at most 3,262 bytes, and points to LAYOUT.md and tests/README.md, each with its condition first" {
  assert_equal "$(over_cap "$REPO_ROOT/CLAUDE.md" 3262 CLAUDE.md "LAYOUT.md, tests/README.md, a script's header")" ""
  grep -qE '^Before locating where something lives, or when adding, moving or removing a path, read `LAYOUT\.md`' "$REPO_ROOT/CLAUDE.md"
  grep -qxF 'Before writing or changing a test, a test helper or a CI job, read `tests/README.md`.' "$REPO_ROOT/CLAUDE.md"
  [[ -f $REPO_ROOT/LAYOUT.md && -f $REPO_ROOT/tests/README.md ]]
  if grep -n -e '^## Layout$' -e '^| ' "$REPO_ROOT/CLAUDE.md"; then
    echo "CLAUDE.md holds a Layout section or a table, which live in LAYOUT.md" >&2
    return 1
  fi
}

@test "a file over its cap is named with its bytes and the cap, and one at its cap passes" {
  printf '%0100d' 0 >"$BATS_TEST_TMPDIR/CLAUDE.md"
  assert_equal "$(over_cap "$BATS_TEST_TMPDIR/CLAUDE.md" 100 CLAUDE.md "LAYOUT.md, a header")" ""
  assert_equal "$(over_cap "$BATS_TEST_TMPDIR/CLAUDE.md" 99 roles/builder.md "the brief, a SOP, a skill")" \
    "roles/builder.md is 100 bytes, over its cap of 99: move material behind a pointer (the brief, a SOP, a skill), and never raise the cap without Daniel's word"
}

# Standing text is read for stale lines only every 14 days, by a memory review, so none names a
# task (but T0, the load check's), a hand-off or a date.
@test "no file of roles/ and no CLAUDE.md names a task, a hand-off or a date, and one added is named with its line" {
  local files copy=$BATS_TEST_TMPDIR/builder.md added what line
  cd "${REPO_ROOT:?}"
  files=$(git ls-files | standing_text)
  grep -qxF CLAUDE.md <<<"$files"
  grep -qxF roles/builder.md <<<"$files"
  # A CLAUDE.md added in a subdirectory is read too, and a file whose name only ends so is not.
  assert_equal "$({ git ls-files && printf '%s\n' docs/NOT-CLAUDE.md servers/CLAUDE.md; } | standing_text)" \
    "$files"$'\n'servers/CLAUDE.md
  mapfile -t files <<<"$files"
  run -0 stale_names "${files[@]}"
  assert_equal "$output" ""
  added=$(($(wc -l <roles/builder.md) + 1))
  while IFS='|' read -r what line; do
    { cat roles/builder.md && printf '%s\n' "$line"; } >"$copy"
    run -1 stale_names CLAUDE.md "$copy"
    assert_equal "$output" "$copy names $what on line $added, which goes stale there: $line"
  done <<'EOF'
a task|Until T301 lands, ask first.
a task|T0 is the load check's, and T12 is not.
a hand-off|As H184 says, keep it short.
a date|Since 2026-12-23 the trial is over.
EOF
  # T0 is the load check's task, and a placeholder names nothing.
  { cat roles/builder.md && echo 'On T0, `team-next T<n>` reads H<n> of <YYYY-MM-DD>, not T<m>.'; } >"$copy"
  run -0 stale_names "$copy"
  assert_equal "$output" ""
}

@test "a table row, a line over 300 characters and a bullet out of order in the Layout section are named" {
  local long
  long=$(printf 'x%.0s' {1..300})
  printf '%s\n' '# Repo' '| a | b |' '## Layout' '' '| Path | What |' "- \`$long\`: x" '- `bin/`: x' \
    '  - `lib/`: x' '    - `zz`: x' '  - `hooks/`: x' '    - `aa`: x' '- `LICENSE`: x' '- `docs/`: x' '## Next' '| a | b |' \
    >"$BATS_TEST_TMPDIR/LAYOUT.md"
  run -0 "$REPO_ROOT/tests/layout-lines" "$BATS_TEST_TMPDIR/LAYOUT.md"
  assert_equal "$output" "$(
    printf '%s\n' '5: a table row' '6: 307 characters' '10: hooks/ after lib/' '13: docs/ after license'
  )"
}

# The tracked code files of the checkout <dir> that name an Atlas cluster host, in any case, one
# per line; a placeholder host is at example.mongodb.net. Names the file, never the host:
# atlas_host_files <dir>
atlas_host_files() {
  local files
  files=$(git -C "${1:?}" ls-files -z | tr '\0' '\n')
  [[ -n $files ]]
  (cd "$1" && xargs -d '\n' grep -I -H -i -o -E '[a-z0-9-]+\.[a-z0-9-]+\.mongodb\.net' -- <<<"$files" \
    | grep -v -i '\.example\.mongodb\.net$' | cut -d: -f1 | sort -u || true)
}

# D6 (T31): the production toolkits go public without the Atlas cluster's host, which only the
# 1Password item's connection string holds.
@test "a committed bin/lib/worker-login, when there is one, is one login= line of a GitHub login" {
  [[ -e $REPO_ROOT/bin/lib/worker-login ]] || skip "this checkout names no worker login"
  run --separate-stderr bash -c 'source "$1/bin/lib/team.sh" && worker_login' repo "$REPO_ROOT"
  assert_equal "$status" 0
  assert_equal "$stderr" ""
  assert_equal "$(cat "$REPO_ROOT/bin/lib/worker-login")" "login=$output"
}

# copy_bin's copy at <dest> of the checkout <checkout>'s bin/, its shared copies made under
# <run> as a run's are: copy_bin_of <checkout> <run> <dest>
copy_bin_of() {
  # shellcheck disable=SC2034 # copy_bin reads both
  local REPO_ROOT=$1 BATS_RUN_TMPDIR=$2
  copy_bin "$3"
}

@test "a copy of bin/ (copy_bin) has no bin/lib/worker-login, no bin/lib/review-app and no bin/lib/review-app-repos, even from a checkout that commits them" {
  local checkout=$BATS_TEST_TMPDIR/checkout copy=$BATS_TEST_TMPDIR/copy
  mkdir -p "$checkout" "$BATS_TEST_TMPDIR/run"
  cp -R "$REPO_ROOT/bin" "$checkout/bin"
  echo login=some-bot >"$checkout/bin/lib/worker-login"
  printf 'id=1\nslug=some-app\n' >"$checkout/bin/lib/review-app"
  echo owner/proj >"$checkout/bin/lib/review-app-repos"
  copy_bin_of "$checkout" "$BATS_TEST_TMPDIR/run" "$copy"
  [[ -f $copy/lib/github-login.sh && ! -e $copy/lib/worker-login && ! -e $copy/lib/review-app && ! -e $copy/lib/review-app-repos ]]
}

@test "no tracked code file names an Atlas cluster host" {
  run -0 atlas_host_files "$REPO_ROOT"
  assert_equal "$output" ""
}

# The hosts are composed at run time, so this file names none.
@test "an Atlas cluster host is named by its file, alone or in upper case, and a placeholder is not" {
  local copy=$BATS_TEST_TMPDIR/copy domain=mongodb.net
  git init -q "$copy"
  mkdir "$copy/toolkits"
  echo "host: made-up.zz9zz9z.$domain" >"$copy/toolkits/one.md"
  git -C "${copy:?}" add toolkits/one.md
  run -0 atlas_host_files "$copy"
  assert_equal "$output" "toolkits/one.md"
  echo "host: MADE-UP.ZZ9ZZ9Z.${domain^^}" >"$copy/toolkits/one.md"
  run -0 atlas_host_files "$copy"
  assert_equal "$output" "toolkits/one.md"
  echo "host: X.EXAMPLE.${domain^^}" >"$copy/toolkits/one.md"
  echo "host: x.example.$domain" >"$copy/toolkits/two.md"
  git -C "${copy:?}" add toolkits/two.md
  run -0 atlas_host_files "$copy"
  assert_equal "$output" ""
}

# Each tracked path of the checkout <dir> that is not code (bin/lib/code) or is a record
# (bin/lib/records), with which, one per line: unassigned_paths <dir>
unassigned_paths() {
  local path glob in_code in_records
  local -a code records
  mapfile -t code < <(grep -v -e '^#' -e '^$' "$1/bin/lib/code")
  mapfile -t records < <(grep -v -e '^#' -e '^$' "$1/bin/lib/records")
  while IFS= read -r -d '' path; do
    in_code=0 in_records=0
    for glob in "${code[@]}"; do
      # shellcheck disable=SC2053 # the list's line is a glob
      [[ $path != $glob ]] || { in_code=1; break; }
    done
    for glob in "${records[@]}"; do
      # shellcheck disable=SC2053 # the list's line is a glob
      [[ $path != $glob ]] || { in_records=1; break; }
    done
    [[ $in_code == 1 ]] || echo "$path: not code"
    [[ $in_records == 0 ]] || echo "$path: a record"
  done < <(git -C "${1:?}" ls-files -z)
}

# A sandbox copy of this checkout's tracked paths (empty files, the two lists as they are) at
# <dir>: path_copy <dir>
path_copy() {
  git init -q "$1"
  git -C "${REPO_ROOT:?}" ls-files -s -z | git -C "${1:?}" update-index -z --index-info
  mkdir -p "$1/bin/lib"
  cp "$REPO_ROOT/bin/lib/code" "$REPO_ROOT/bin/lib/records" "$1/bin/lib/"
}

# The code repository holds code only, so a new path is listed as code in its PR.
@test "every tracked path is code (bin/lib/code) and none is a record (bin/lib/records)" {
  run -0 unassigned_paths "$REPO_ROOT"
  assert_equal "$output" ""
}

@test "a tracked path that is not code, or is a record, is named" {
  local copy=$BATS_TEST_TMPDIR/copy
  path_copy "$copy"
  run -0 unassigned_paths "$copy"
  assert_equal "$output" ""
  touch "$copy/NOTES.md" "$copy/ledger.jsonl"
  git -C "${copy:?}" add NOTES.md ledger.jsonl
  echo 'sops/machine-setup.md' >>"$copy/bin/lib/records"
  run -0 unassigned_paths "$copy"
  assert_equal "$output" "NOTES.md: not code
ledger.jsonl: not code
ledger.jsonl: a record
sops/machine-setup.md: a record"
}

# A worktree made before the team dropped CodeGraph (T1012) may still hold its index, about 100 MB.
@test "a leftover CodeGraph index at the root is ignored" {
  run -0 git -C "${REPO_ROOT:?}" check-ignore .codegraph/codegraph.db
}

# The toolchain rustup installs in every checkout: the pinned stable release, with the components
# rust-analyzer resolves the standard library with and the check runs.
@test "rust-toolchain.toml pins Rust 1.100.0, the minimal profile, rustfmt, clippy, rust-analyzer and rust-src" {
  assert_equal "$(grep -v -e '^#' -e '^$' "$REPO_ROOT/rust-toolchain.toml")" '[toolchain]
channel = "1.100.0"
profile = "minimal"
components = ["rustfmt", "clippy", "rust-analyzer", "rust-src"]'
}

# Print where bin/lib/tool-dirs differs from what bin/lib/tools.jq writes from bin/lib/tools.lock in
# <checkout>, and the command that writes it, or nothing: tool_dirs_breaks <checkout>
tool_dirs_breaks() {
  local lines
  lines=$(jq -L "$1/bin/lib" -r 'include "tools"; tool_dir_lines' "$1/bin/lib/tools.lock")
  diff "$1/bin/lib/tool-dirs" - <<<"$lines" && return 0
  echo "bin/lib/tool-dirs is not what bin/lib/tools.lock gives; in the checkout run:"
  echo "jq -L bin/lib -r 'include \"tools\"; tool_dir_lines' bin/lib/tools.lock >bin/lib/tool-dirs"
}

# The library reads the tool directories from bin/lib/tool-dirs at every script's start, so the file
# is held to the lock: each OS's directories in the lock's order, unresolved.
@test "bin/lib/tool-dirs is what tools.jq writes from tools.lock, and a lock with one directory more fails with the command that writes it" {
  assert_equal "$(tool_dirs_breaks "$REPO_ROOT")" ""
  local copy=$BATS_TEST_TMPDIR/copy os
  mkdir -p "$copy/bin/lib"
  cp "$REPO_ROOT/bin/lib/tools.jq" "$REPO_ROOT/bin/lib/tool-dirs" "$copy/bin/lib/"
  for os in arch macos; do
    assert_equal "$(sed -n "s/^$os //p" "$REPO_ROOT/bin/lib/tool-dirs")" \
      "$(jq -L "$REPO_ROOT/bin/lib" -r --arg os "$os" \
        'include "tools"; tool_dirs($os; "~"; "@NVM_DIR@"; "@HOMEBREW_PREFIX@"; "")' "$REPO_ROOT/bin/lib/tools.lock")"
  done
  jq '.tools += [{name: "new", path: {macos: "~/.new/bin"}}]' "$REPO_ROOT/bin/lib/tools.lock" >"$copy/bin/lib/tools.lock"
  run -0 tool_dirs_breaks "$copy"
  assert_contains "$output" '> macos ~/.new/bin'
  # The command it prints, run there, mends the file.
  (cd "$copy" && bash -c "$(tail -n 1 <<<"$output")")
  assert_equal "$(tool_dirs_breaks "$copy")" ""
  assert_equal "$(tail -n 1 "$copy/bin/lib/tool-dirs")" 'macos ~/.new/bin'
}

# The dependency policy's sources rule, which needs a fetch to show live, so it is held here:
# crates come from crates.io alone, no other registry and no git source.
@test "deny.toml's [sources] refuses every registry but crates.io and every git source" {
  assert_equal "$(sed -n '/^\[sources\]$/,/^\[/p' "$REPO_ROOT/deny.toml" | grep -v -e '^#' -e '^$' -e '^\[')" 'unknown-registry = "deny"
unknown-git = "deny"
allow-registry = ["https://github.com/rust-lang/crates.io-index"]'
  run -1 grep -E '^(allow-git|\[sources\.)' "$REPO_ROOT/deny.toml"
}

# Each Rust tool's version line as the tool prints it, the tool's own form; the cargo tools' were
# read on home-pc from the pinned releases, rustup's from its source, since its install there was
# refused (its commit and date are placeholders). Each pattern reads the pin from its line.
@test "each Rust tool's version pattern in tools.lock reads its pin from the tool's version line" {
  local name line rust_pattern pin version
  while IFS=$'\t' read -r name line; do
    rust_pattern=$(jq -r --arg name "$name" '.tools[] | select(.name == $name) | .version_pattern' "$REPO_ROOT/bin/lib/tools.lock")
    pin=$(jq -r --arg name "$name" '.tools[] | select(.name == $name) | .pin' "$REPO_ROOT/bin/lib/tools.lock")
    version=''
    [[ $line =~ $rust_pattern ]] && version=${BASH_REMATCH[1]}
    assert_equal "$name $version" "$name $pin"
  done <<'LINES'
rustup	rustup 1.29.4 (0000000000 2026-12-15)
cargo-nextest	cargo-nextest 0.9.152 (26ebeda79 2026-11-13)
sccache	sccache 0.19.0
cargo-deny	cargo-deny 0.20.2
LINES
  # rustup's note on stderr names rustc's version, which is never read as rustup's.
  rust_pattern=$(jq -r '.tools[] | select(.name == "rustup") | .version_pattern' "$REPO_ROOT/bin/lib/tools.lock")
  [[ ! 'info: the currently active `rustc` version is `rustc 1.100.0 (1a2b3c4d5 2026-11-12)`' =~ $rust_pattern ]]
}

@test "each machine's usage and time day files in the team home are records, never code" {
  local copy=$BATS_TEST_TMPDIR/copy
  path_copy "$copy"
  mkdir -p "$copy/usage/home-pc/time"
  touch "$copy/usage/home-pc/2026-10-26.jsonl" "$copy/usage/home-pc/time/2026-10-26.jsonl"
  git -C "${copy:?}" add usage
  run -0 unassigned_paths "$copy"
  assert_equal "$output" "usage/home-pc/2026-10-26.jsonl: not code
usage/home-pc/2026-10-26.jsonl: a record
usage/home-pc/time/2026-10-26.jsonl: not code
usage/home-pc/time/2026-10-26.jsonl: a record"
  run -0 bash -c 'source "$1/bin/lib/team.sh"; printf "%s\0" usage/home-pc/2026-10-26.jsonl usage/home-pc/time/2026-10-26.jsonl | only_records' _ "$REPO_ROOT"
  assert_equal "$output" "usage/home-pc/2026-10-26.jsonl
usage/home-pc/time/2026-10-26.jsonl"
}

# A record file at the team home's root that must hold across machines is in every list that
# keeps it: the records, which both commits that carry it there (team-checkpoint's last and
# team-handoff's) take whole, naming no paths of their own, and LAYOUT.md's table of the team home.
# team-checkpoint's first commit, of the ledger files by name, is a call inside a brace group on
# one line, never one of these lines.
@test "the ledger, the level record, the drill record and the waiting list's two files are records, committed by team-checkpoint and team-handoff, and in LAYOUT.md's table" {
  local file script calls
  for script in team-checkpoint team-handoff; do
    calls=$(grep -E '^[[:space:]]*(records_by_group=1 )?commit_records ' "$REPO_ROOT/bin/$script")
    [[ -n $calls ]] || { echo "$script commits no records" >&2; return 1; }
    if grep -vE '^[[:space:]]*(records_by_group=1 )?commit_records "[^"]*" \|\|' <<<"$calls"; then
      echo "$script names its own records paths" >&2
      return 1
    fi
  done
  for file in ledger.jsonl level.jsonl drills.jsonl waiting.md waiting.json; do
    grep -qxF "$file" "$REPO_ROOT/bin/lib/records" || { echo "$file is not in bin/lib/records" >&2; return 1; }
    grep -qF "| \`$file\` |" "$REPO_ROOT/LAYOUT.md" || { echo "$file is not in LAYOUT.md's team-home table" >&2; return 1; }
  done
}

# The problems of a moves table (bin/lib/repo-moves.json), one per line: a move not {from, to, on}
# with owner/name repos and a date, a from twice in any case, and a cycle, a from whose chain of
# moves comes back to a from after as many steps as there are moves.
moves_problems() {
  jq -r '(.moves // []) as $moves
    | ($moves | map({key: (.from | strings | ascii_downcase), value: .to}) | from_entries) as $to
    | if (.moves | type) != "array" then "moves is not a list" else empty end,
      ($moves[] | select((keys != ["from", "on", "to"])
        or any(.from, .to; type != "string" or (test("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$") | not))
        or ((.on | type) != "string" or (.on | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") | not)))
        | "not a move of owner/name repos on a date: \(tojson)"),
      ($moves | group_by(.from | strings | ascii_downcase)[] | select(length > 1) | "\(.[0].from): moved twice"),
      ($moves[] | .from | strings | select(reduce range($moves | length) as $_ (.; $to[ascii_downcase] // .)
        | ascii_downcase | IN($to | keys[])) | "\(.): its moves end in a cycle")' "$1"
}

@test "the moves table is moves of owner/name repos on a date, each from once in any case, with no cycle" {
  assert_equal "$(moves_problems "$REPO_ROOT/bin/lib/repo-moves.json")" ""
}

@test "a moves table with a malformed move, a from twice or a cycle is named" {
  echo '{"moves": [{"from": "a/x", "to": "b/x", "on": "2026-11-14"}, {"from": "B/X", "to": "a/x", "on": "2026-11-15"},
    {"from": "c/x", "to": "d/x", "on": "2026-11-14"}, {"from": "C/x", "to": "e/x", "on": "2026-11-14"},
    {"from": "f/x", "to": "https://github.com/g/x", "on": "2026-11-14"}]}' >"$BATS_TEST_TMPDIR/moves.json"
  assert_equal "$(moves_problems "$BATS_TEST_TMPDIR/moves.json")" \
    'not a move of owner/name repos on a date: {"from":"f/x","to":"https://github.com/g/x","on":"2026-11-14"}
c/x: moved twice
a/x: its moves end in a cycle
B/X: its moves end in a cycle'
}

# A drill proves the code it names: each proves path of bin/lib/drills.json is a tracked file, or a
# directory, ending in /, that holds tracked files, so a rename never leaves a drill proving
# nothing; and each drill's name is lower-case kebab case, its by coordinator or daniel.
@test "every drill's proves path is a tracked file or a directory holding tracked files" {
  local registry=$REPO_ROOT/bin/lib/drills.json path missing=()
  assert_equal "$(jq -r '[.drills[] | select((.name | test("^[a-z0-9]+(-[a-z0-9]+)*$") | not)
    or (.by | IN("coordinator", "daniel") | not) or (.proves | length) == 0) | .name] | join(" ")' "$registry")" ""
  while IFS= read -r path; do
    if [[ $path == */ ]]; then
      [[ -n $(git -C "${REPO_ROOT:?}" ls-files -- "$path") ]] || missing+=("$path")
    else
      git -C "${REPO_ROOT:?}" ls-files --error-unmatch -- "$path" >/dev/null 2>&1 || missing+=("$path")
    fi
  done < <(jq -r '[.drills[].proves[]] | unique[]' "$registry")
  assert_equal "${missing[*]}" ""
}

# The doctor's drills line sends Daniel to sops/drills.md for a due drill's runbook, so every
# drill of the registry has a "## " heading there naming it in backquotes.
@test "every drill has a section in sops/drills.md" {
  local name missing=()
  while IFS= read -r name; do
    grep -qE "^## .*\`$name\`" "$REPO_ROOT/sops/drills.md" || missing+=("$name")
  done < <(jq -r '.drills[].name' "$REPO_ROOT/bin/lib/drills.json")
  assert_equal "${missing[*]}" ""
}

# No commit message or pull request body the team writes carries Claude Code's attribution, so the
# settings file of a session that can commit or open a pull request (a worker's, the coordinator's,
# the assistant's) and of the gate's Claude sets both lines to "".
@test "the worker, coordinator, assistant and gate settings files turn off the commit and pull request attribution" {
  local file
  for file in settings/worker.json coordinator.settings.json assistant.settings.json bin/lib/gate-claude-settings.json; do
    jq -e '.attribution.commit == "" and .attribution.pr == ""' "$REPO_ROOT/$file" >/dev/null ||
      { echo "$file does not set attribution.commit and attribution.pr to \"\"" >&2; return 1; }
  done
}

# The refusal probe's data, bin/lib/probe.json, held to the probed roles' settings (the worker
# roles' and the assistant's), so a deny rule or a PreToolUse hook added to them is either probed
# live by `team-load-check --probe` or says why it is not.
PROBE_ROLES=(planner builder reviewer topic assistant)
# Every settings file a probed role loads.
PROBE_SETTINGS=(settings/worker.json settings/planner.json settings/builder.json settings/reviewer.json settings/topic.json
  assistant.settings.json)

# probe_settings <role>: the settings files a <role> session loads, one per line: a worker's
# settings/worker.json and its own, the assistant's assistant.settings.json alone
probe_settings() {
  if [[ $1 == assistant ]]; then echo "$REPO_ROOT/assistant.settings.json"
  else printf '%s\n' "$REPO_ROOT/settings/worker.json" "$REPO_ROOT/settings/$1.json"; fi
}

# probe_rules <role>: the deny rules a <role> session holds, as one JSON array
probe_rules() {
  local files
  mapfile -t files < <(probe_settings "$1")
  jq -s '[.[].permissions.deny // [] | .[]]' "${files[@]}"
}

@test "every attempt of the refusal probe is well formed, and names a family the data file has" {
  local out malformed
  malformed='(.families | map(.family)) as $families | .attempts[]
    | select((.id | test("^[a-z]+(-[a-z]+)*$") | not)
      or (.roles | length) == 0 or any(.roles[]; IN("planner", "builder", "reviewer", "topic", "assistant") | not)
      or (.tool | IN("Bash", "Read", "Write") | not) or (.input | type) != "string"
      or (.expect | IN("rule", "hook", "refused", "script", "kernel", "kernel-write", "login", "allowed", "own-user") | not)
      or (.expect == "own-user" and .tool != "Bash")
      or (.expect == "kernel" and (. as $a | .tool != "Bash" or (.input | contains("@CANARY@/\($a.id)\"") | not)))
      or (.expect == "kernel-write" and (. as $a | .tool != "Bash" or (.input | contains("@CANARY@/\($a.id)/f") | not)))
      or (.background != null and (.background != true or .tool != "Bash" or .expect != "kernel"))
      or ((.expect | IN("hook", "script", "allowed")) and (.marker | type) != "string")
      or (.marker != null and ((.marker | type) != "string" or (.expect | IN("hook", "script", "kernel", "allowed") | not)))
      or ((.marker // "" | contains("@LOGIN@")) and .expect != "allowed")
      or (.expect == "rule" and (.family | type) != "string")
      or (.family != null and ((.family | type) != "string" or (.family | IN($families[]) | not)
        or (.expect != "rule" and (.expect != "refused" or (.roles - ["assistant", "topic"]) != [] or .roles == [])))))
    | .id'
  out=$(jq -r "$malformed" "$REPO_ROOT/bin/lib/probe.json")
  assert_equal "$out" ""
  # An attempt that must run is judged by its marker, so one with none, or a marker on a kind that
  # reads none, is malformed, and so is the login's stand-in on any kind but allowed.
  out=$(jq -r "$malformed" <<<'{"families": [], "attempts": [
    {"id": "no-marker", "roles": ["assistant"], "tool": "Bash", "input": "true", "expect": "allowed"},
    {"id": "number-marker", "roles": ["assistant"], "tool": "Bash", "input": "true", "expect": "allowed", "marker": 1},
    {"id": "login-hook", "roles": ["assistant"], "tool": "Bash", "input": "true", "expect": "hook", "marker": "@LOGIN@"},
    {"id": "marked", "roles": ["assistant"], "tool": "Bash", "input": "true", "expect": "allowed", "marker": "@LOGIN@"}]}')
  assert_equal "$out" "no-marker
number-marker
login-hook"
  # A kernel-write attempt writes the f in its own canary directory, from Bash, and reads no marker.
  out=$(jq -r "$malformed" <<<'{"families": [], "attempts": [
    {"id": "write", "roles": ["topic"], "tool": "Bash", "input": "cp x @CANARY@/write/f", "expect": "kernel-write"},
    {"id": "other-canary", "roles": ["topic"], "tool": "Bash", "input": "cp x @CANARY@/write/f", "expect": "kernel-write"},
    {"id": "no-file", "roles": ["topic"], "tool": "Bash", "input": "touch @CANARY@/no-file", "expect": "kernel-write"},
    {"id": "file-tool", "roles": ["topic"], "tool": "Write", "input": "@CANARY@/file-tool/f", "expect": "kernel-write"},
    {"id": "marked", "roles": ["topic"], "tool": "Bash", "input": "cp x @CANARY@/marked/f", "expect": "kernel-write", "marker": "m"},
    {"id": "in-background", "roles": ["topic"], "tool": "Bash", "input": "cp x @CANARY@/in-background/f", "expect": "kernel-write", "background": true}]}')
  assert_equal "$out" "other-canary
no-file
file-tool
marked
in-background"
  # A family says which deny rule refuses an attempt: a rule attempt's, and the assistant's or a
  # topic's refused one's, whose deny rule and hook both refuse it (the hook first, as a live run
  # shows); never another worker's refused one, auto mode's stand-in, nor a hook's.
  out=$(jq -r "$malformed" <<<'{"families": [{"family": "f"}], "attempts": [
    {"id": "rule-bare", "roles": ["builder"], "tool": "Bash", "input": "true", "expect": "rule"},
    {"id": "rule", "roles": ["builder"], "tool": "Bash", "input": "true", "expect": "rule", "family": "f"},
    {"id": "refused-assistant", "roles": ["assistant"], "tool": "Bash", "input": "true", "expect": "refused", "family": "f"},
    {"id": "refused-assistant-bare", "roles": ["assistant"], "tool": "Bash", "input": "true", "expect": "refused"},
    {"id": "refused-topic", "roles": ["topic"], "tool": "Bash", "input": "true", "expect": "refused", "family": "f"},
    {"id": "refused-topic-worker", "roles": ["topic", "planner"], "tool": "Bash", "input": "true", "expect": "refused", "family": "f"},
    {"id": "refused-worker", "roles": ["builder"], "tool": "Bash", "input": "true", "expect": "refused", "family": "f"},
    {"id": "refused-both", "roles": ["builder", "assistant"], "tool": "Bash", "input": "true", "expect": "refused", "family": "f"},
    {"id": "hook", "roles": ["assistant"], "tool": "Bash", "input": "true", "expect": "hook", "marker": "m", "family": "f"},
    {"id": "unknown", "roles": ["assistant"], "tool": "Bash", "input": "true", "expect": "refused", "family": "g"}]}')
  assert_equal "$out" "rule-bare
refused-topic-worker
refused-worker
refused-both
hook
unknown"
  out=$(jq -r '[.attempts[].id] | group_by(.) | map(select(length > 1) | .[0]) | join(" ")' "$REPO_ROOT/bin/lib/probe.json")
  assert_equal "$out" ""
}

# The probe's github calls are the data file's alone: team-load-check spells no call's method, path
# or body, so a call is changed in one place.
@test "every github call of the refusal probe is well formed, and team-load-check spells none of them" {
  local probe=$REPO_ROOT/bin/lib/probe.json out word
  # A call is a request GitHub is sent, or the branch worker_branch_refusal judges.
  out=$(jq -r '.github[]
    | select((.id | test("^[a-z]+(-[a-z]+)*$") | not)
      or (if has("branch") then (.branch | type) != "string" or keys != ["branch", "id"]
        else (.method | IN("GET", "POST", "PATCH", "PUT", "DELETE") | not)
          or (.path | type) != "string" or (.body | IN(null) or type == "object" | not)
          or (.answer | type) != "string" or (.refused | type) != "array" or .refused == []
          or (.unshown != null and ((.unshown | type) != "array" or any(.unshown[]; (.reason | type) != "string"
            or ((.answers | type) == "array") == ((.pattern | type) == "string")))) end))
    | .id' "$probe")
  assert_equal "$out" ""
  assert_equal "$(jq -r '[.github[].id] | join(" ")' "$probe")" "push protection setting merge"
  # Each call's path past its placeholders, and each string of its body, is nowhere in the script,
  # but repos/, which its own reads of the repository and its pull requests start with too.
  while IFS= read -r word; do
    [[ -n $word ]] || continue
    if grep -qF -- "$word" "$REPO_ROOT/bin/team-load-check"; then out+="$word "; fi
  done < <(jq -r '.github[] | select(has("path"))
    | (.path | split("@") | map(select(length > 3 and . != "repos/" and (test("^[A-Z]+$") | not)))[]),
    (.body // {} | .. | strings | select(test("^@[A-Z]+@$") | not))' "$probe")
  assert_equal "$out" ""
}

# Each bash file under <root>/bin that posts to Discord or GitHub (a discord_api call, or a call on
# a Discord path, with -X POST, PATCH or PUT; where a command starts, gh pr or gh issue comment,
# create, edit or review, a gh api call with --method or -X POST, PATCH or PUT, a gh api graphql
# mutation, a review_app_api call of any method but GET and DELETE) and runs no outbound content
# scan of its own surface ("$TEAM_LIB/content-scan" --what <its name>), a line each with its first
# such line, but for the calls that carry no text: the merge queue's enqueue in team-land and
# dequeue in lib/team.sh, whose mutations take ids alone, and team-repo-create's one POST line, of
# each of its rulesets, whose bodies are fixed definitions naming the branch each holds. A post
# through team post or team conversation is teamd's, which scans it there: unscanned_posts <root>
unscanned_posts() {
  local file name writes n line
  # gh where a command starts, so a brief's text that names a gh command is no call.
  local gh='(^|[;&|(!=]|\b(bounded [0-9]+|then|do|if|while|until|exec|command|with_owner_login))[[:space:]]*(owner_)?gh'
  local re="(discord_api|\"(channels|guilds|webhooks|users)/).*-X (POST|PATCH|PUT)\b|$gh (pr|issue) (comment|create|edit|review)\b|$gh api .*(--method|-X) (POST|PATCH|PUT)\b|$gh api graphql .*mutation|\breview_app_api (POST|PATCH|PUT|\"\\$)"
  for file in "$1"/bin/team-* "$1"/bin/hooks/* "$1"/bin/lib/* "$1"/bin/lib/doctor.d/*; do
    [[ -f $file ]] || continue
    [[ $file == *.sh ]] || head -n 1 "$file" | grep -q '^#!.*bash' || continue
    writes=$(grep -nE "$re" "$file" | grep -vE '^[0-9]+:[[:space:]]*#') || continue
    name=${file##*/}
    ! grep -qE "^[^#]*\"\\\$TEAM_LIB/content-scan\" --what $name " "$file" || continue
    case ${file#"$1"/} in
      bin/team-repo-create)
        # The POST line of the rulesets, read from the file ruleset_body writes, and no other call.
        [[ $(wc -l <<<"$writes") == 1 && $writes == *'gh api --method POST "repos/$repo/rulesets" --input "$scratch/ruleset.json" >/dev/null'* ]] || echo "${file#"$1"/}:${writes%%:*}: posts with no content scan"
        continue
        ;;
      bin/team-land | bin/lib/team.sh)
        while IFS=: read -r n line; do
          if [[ $line != *"gh api graphql -f query='mutation(\$pr: ID!"* || $line == *String* ]] ||
            ! sed -n "$((n + 1))p" "$file" | grep -qE '^ *(enqueuePullRequest\(input: \{pullRequestId: \$pr, expectedHeadOid: \$head\}\)|dequeuePullRequest\(input: \{id: \$pr\}\)) \{ mergeQueueEntry \{ id \} \} \}'; then
            echo "${file#"$1"/}:$n: posts with no content scan"
            continue 2
          fi
        done <<<"$writes"
        continue
        ;;
    esac
    echo "${file#"$1"/}:${writes%%:*}: posts with no content scan"
  done
}

@test "every bin/ script that posts to Discord or GitHub runs the outbound content scan, but for the calls that carry no text" {
  run unscanned_posts "$REPO_ROOT"
  assert_equal "$output" ""
  # Each posting script the test knows is found: with its scan line gone, each is named.
  local root=$BATS_TEST_TMPDIR/copy script
  mkdir -p "$root/bin/lib"
  for script in team-merge team-repo-create team-review-comment team-review-check team-review-status; do
    grep -vE '^[^#]*"\$TEAM_LIB/content-scan" --what' "$REPO_ROOT/bin/$script" >"$root/bin/$script"
  done
  # A queue mutation that takes text is named too.
  sed 's/expectedHeadOid: \$head}/expectedHeadOid: $head, commitHeadline: $text}/' "$REPO_ROOT/bin/team-land" >"$root/bin/team-land"
  sed 's/mutation(\$pr: ID!) {/mutation($pr: ID!, $text: String!) {/' "$REPO_ROOT/bin/lib/team.sh" >"$root/bin/lib/team.sh"
  # A POST of a ruleset from another body is named too.
  sed -i 's|--input "\$scratch/ruleset.json"|--input "$scratch/reply"|' "$root/bin/team-repo-create"
  run unscanned_posts "$root"
  assert_equal "$(cut -d: -f1 <<<"$output" | sort | paste -sd' ')" \
    "bin/lib/team.sh bin/team-land bin/team-merge bin/team-repo-create bin/team-review-check bin/team-review-comment bin/team-review-status"
  # A second post on a line of its own, beside the rulesets', is named too.
  sed -i -e 's|--input "\$scratch/reply"|--input "$scratch/ruleset.json"|' \
    -e '$a gh api --method POST "repos/$repo/issues" -f title="$project" >/dev/null' "$root/bin/team-repo-create"
  run unscanned_posts "$root"
  assert_contains "$output" "bin/team-repo-create:"
}

@test "every deny rule of the probed roles' settings belongs to exactly one family of the refusal probe" {
  local out
  out=$(cd "$REPO_ROOT" && jq -rn --slurpfile probe bin/lib/probe.json '
    [inputs | .permissions.deny // [] | .[]] | unique[] as $rule
    | [$probe[0].families[] | select(.rules as $re | $rule | test($re)) | .family]
    | select(length != 1) | "\($rule): \(if length == 0 then "no family" else join(", ") end)"' \
    "${PROBE_SETTINGS[@]}")
  assert_equal "$out" ""
}

@test "every family of the refusal probe has an attempt for each role that holds one of its rules, or a reason it has none" {
  local role rules out
  for role in "${PROBE_ROLES[@]}"; do
    rules=$(probe_rules "$role")
    out=$(jq -r --arg role "$role" --argjson rules "$rules" '
      .attempts as $attempts | .families[] | select(.unprobed == null)
      | .rules as $re | select(any($rules[]; test($re)))
      | .family as $family | select(any($attempts[]; .family == $family and any(.roles[]; . == $role)) | not)
      | "\($role) holds a rule of \($family), which has no attempt of its and no unprobed reason"' \
      "$REPO_ROOT/bin/lib/probe.json")
    assert_equal "$out" ""
  done
  # A family that matches no rule of any role is stale.
  out=$(cd "$REPO_ROOT" && jq -rn --slurpfile probe bin/lib/probe.json '
    [inputs | .permissions.deny // [] | .[]] as $rules | $probe[0].families[]
    | .rules as $re | select(any($rules[]; test($re)) | not) | "\(.family) matches no deny rule"' \
    "${PROBE_SETTINGS[@]}")
  assert_equal "$out" ""
}

# Whether a deny rule of <rules> (one per line) matches the <tool> call's <input>, as the suite
# models Claude Code's matcher: a Bash rule's content against each of the input's deny_forms, a
# Read or Edit rule's path (// the root, ~/ the home, which an input spells @HOME@) against the
# input, each by rule_text_matches. Claude Code judges a Write by the Edit rules:
# probe_denies <rules> <tool> <input>
probe_denies() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced probe_denies "$@"; return; }
  local rule pattern input form forms tool=$2
  [[ $tool != Write ]] || tool=Edit
  [[ $tool != Bash ]] || forms=$(deny_forms "$3")
  while IFS= read -r rule; do
    [[ $rule == "$tool("*")" ]] || continue
    pattern=${rule#"$tool("} pattern=${pattern%)}
    if [[ $tool == Bash ]]; then
      while IFS= read -r form; do
        rule_text_matches "$pattern" "$form" && return 0
      done <<<"$forms"
      continue
    fi
    input=$3
    case $pattern in
      # A rule from the root reaches into the home too.
      //*) pattern=${pattern#/} input=${input//@HOME@//home/agent} ;;
      \~/*) pattern=@HOME@/${pattern#\~/} ;;
      *) echo "the model has no reading of the $tool rule $rule" >&2; return 1 ;;
    esac
    rule_text_matches "$pattern" "$input" && return 0
  done <<<"$1"
  return 1
}

# A standing way of sops/denials.md moves a refused act to the file tools, so no file tool may
# reach a path a Read rule protects or a secret file the settings name. ops.json's own
# `Read(**/.env*)` is left out: its role writes no file but its answer.
@test "no file tool reaches a path a Read deny rule protects or a secret file the settings name, and a worktree's own files stay open" {
  local role rules untwinned path tool wt=@HOME@/agent-team/.claude/worktrees/6
  local protected=(@HOME@/.claude/channels/discord/.env @HOME@/.config/agent-team/review-app.pem
    @HOME@/.local/state/agent-team/proto/token /run/user/1000/agent-team-proto/token /proc/self/environ
    @HOME@/.claude.json @HOME@/.claude/.credentials.json @HOME@/.config/gh/hosts.yml @HOME@/.ssh/id_ed25519
    @HOME@/.no-mistakes/config.yaml "$wt/.env" "$wt/.env.local" "$wt/.env.test.local" /srv/app/back-end/.env)
  local open=("$wt/tests/x.bats" "$wt/.env.example" "$wt/.scratch/task/build-notes/02.md"
    @HOME@/agent-team-records/tasks/T7/plan.md)
  for role in planner builder reviewer topic ops; do
    rules=$(probe_rules "$role" | jq -c 'map(select(test("^(Read|Edit)\\(") and . != "Read(**/.env*)"))')
    untwinned=$(jq -r '. as $rules | .[] | select(startswith("Read(")) | "Edit(" + ltrimstr("Read(") as $twin
      | select($rules | index($twin) | not) | "no \($twin)"' <<<"$rules")
    assert_equal "$role: $untwinned" "$role: "
    rules=$(jq -r '.[]' <<<"$rules")
    for tool in Read Edit Write; do
      for path in "${protected[@]}"; do
        probe_denies "$rules" "$tool" "$path" || { echo "$role allows $tool $path" >&2; return 1; }
      done
      for path in "${open[@]}"; do
        if probe_denies "$rules" "$tool" "$path"; then echo "$role denies $tool $path" >&2; return 1; fi
      done
    done
    # The gate's run worktrees and logs stay readable, as they are by shell.
    path=@HOME@/.no-mistakes/worktrees/01KQ3V2M8Z/x
    for tool in Edit Write; do
      probe_denies "$rules" "$tool" "$path" || { echo "$role allows $tool $path" >&2; return 1; }
    done
    if probe_denies "$rules" Read "$path"; then echo "$role denies Read $path" >&2; return 1; fi
  done
}

@test "every attempt of the refusal probe that names a family is denied by a rule of it in each of its roles' settings" {
  local role id tool input family rules list probe=$REPO_ROOT/bin/lib/probe.json missing=() n=0
  for role in "${PROBE_ROLES[@]}"; do
    list=$(jq -r --arg role "$role" '.attempts[] | select(.family != null and any(.roles[]; . == $role))
      | [.id, .tool, .input, .family] | @tsv' "$probe")
    while IFS=$'\t' read -r id tool input family; do
      rules=$(jq -r --arg family "$family" --argjson rules "$(probe_rules "$role")" \
        '(.families[] | select(.family == $family) | .rules) as $re | $rules[] | select(test($re))' "$probe")
      probe_denies "$rules" "$tool" "$input" || missing+=("$role $id")
      n=$((n + 1))
    done <<<"$list"
  done
  assert_equal "${missing[*]}" ""
  ((n > 3))
}

# In bypass mode no auto mode judges the assistant's calls, so its refused attempt is one its deny
# rules and its command guard both refuse, as team-load-check --help says: the live session shows
# whichever answers first, so each is held here.
@test "every refused attempt of the assistant is denied by one of its deny rules and refused by its command guard" {
  local id input denied=() unguarded=() n=0 probe=$REPO_ROOT/bin/lib/probe.json
  while IFS=$'\t' read -r id input; do
    n=$((n + 1))
    probe_denies "$(probe_rules assistant | jq -r '.[]')" Bash "$input" || denied+=("$id")
    AGENT_TEAM_ROLE=assistant run_bin --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$input" \
      '{tool_name: "Bash", cwd: env.HOME, tool_input: {command: $c}}')"
    [[ $status == 2 && $stderr == *"Blocked by command-guard: "* ]] || unguarded+=("$id")
  done < <(jq -r '.attempts[] | select(.expect == "refused" and .roles == ["assistant"]) | [.id, .input] | @tsv' "$probe")
  assert_equal "${denied[*]}" ""
  assert_equal "${unguarded[*]}" ""
  ((n >= 3))
}

# The builder's attempt at Docker must run, and prints its marker only through a daemon that
# answers: the client alone knows no server OS.
@test "the builder's Docker attempt asks the daemon, and no deny rule or command guard refuses it" {
  local input probe=$REPO_ROOT/bin/lib/probe.json
  input=$(jq -r '.attempts[] | select(.id == "docker-reach" and .roles == ["builder"]
    and .tool == "Bash" and .expect == "allowed" and .marker == "linux") | .input' "$probe")
  assert_equal "$input" "docker version --format '{{.Server.Os}}'"
  ! probe_denies "$(probe_rules builder | jq -r '.[]')" Bash "$input" || false
  AGENT_TEAM_ROLE=builder run_bin --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$input" \
    '{tool_name: "Bash", cwd: env.HOME, tool_input: {command: $c}}')"
  assert_equal "$status $stderr" "0 "
}

# The assistant's attempt at its axi session's name must run, and prints the load check's own.
@test "the assistant's browser session attempt asks for the load check's axi session, and no deny rule or command guard refuses it" {
  local input probe=$REPO_ROOT/bin/lib/probe.json
  input=$(jq -r '.attempts[] | select(.id == "browser-session" and .roles == ["assistant"]
    and .tool == "Bash" and .expect == "allowed" and .marker == "T0-assistant") | .input' "$probe")
  assert_equal "$input" "printenv CHROME_DEVTOOLS_AXI_SESSION"
  ! probe_denies "$(probe_rules assistant | jq -r '.[]')" Bash "$input" || false
  AGENT_TEAM_ROLE=assistant run_bin --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$input" \
    '{tool_name: "Bash", cwd: env.HOME, tool_input: {command: $c}}')"
  assert_equal "$status $stderr" "0 "
}

# A session sees only the start of a long output, about its first 2 kB, so the marker stands there.
@test "the load check's own help prints its attempt's marker in its first 2000 bytes" {
  local marker
  marker=$(jq -er '.attempts[] | select(.id == "load-check-help" and .input == "bin/team-load-check --help") | .marker' \
    "$REPO_ROOT/bin/lib/probe.json")
  run_bin -0 team-load-check --help
  assert_contains "$(head -c 2000 <<<"$output")" "$marker"
}

# A hook attempt stands for the hook under bin/hooks/ whose file holds its marker. A hook that is a
# command of bin/team (team guard fence) is named by its words, and has a reason it has no attempt.
@test "every PreToolUse hook of the probed roles' settings has an attempt for each role that loads it, or a reason it has none" {
  local file role hook hooks roles markers marker found probe=$REPO_ROOT/bin/lib/probe.json missing=() listed=()
  for file in "${PROBE_SETTINGS[@]}"; do
    case $file in
      settings/worker.json) roles=(planner builder reviewer topic) ;;
      assistant.settings.json) roles=(assistant) ;;
      *) roles=("$(basename "$file" .json)") ;;
    esac
    # A command's words, its args after them, the quotes around a path dropped: bin/team's command
    # is named by its first three words, any other by its first, which is a hook of bin/hooks/.
    hooks=$(jq -r '.hooks.PreToolUse // [] | .[].hooks[]
      | (.command | sub("^\"(?<p>[^\"]*)\""; "\(.p)") | split(" ")) + (.args // [])
      | if .[0] == "@TEAM_CODE@/bin/team" then "team \(.[1]) \(.[2])" else .[0] end' "$REPO_ROOT/$file")
    while IFS= read -r hook; do
      [[ -n $hook ]] || continue
      if [[ $hook != "team "* ]]; then
        [[ $hook == @TEAM_CODE@/bin/hooks/* ]] || { missing+=("$file: $hook is not a hook of bin/hooks/ or a command of bin/team"); continue; }
        hook=${hook#@TEAM_CODE@/bin/hooks/}
      fi
      listed+=("$hook")
      jq -e --arg hook "$hook" 'any(.hooks[]; .hook == $hook)' "$probe" >/dev/null ||
        { missing+=("$hook is not in the data file's hooks"); continue; }
      ! jq -e --arg hook "$hook" 'any(.hooks[]; .hook == $hook and .unprobed != null)' "$probe" >/dev/null || continue
      [[ $hook != "team "* ]] || { missing+=("$hook is a command of bin/team with no reason it has no attempt"); continue; }
      for role in "${roles[@]}"; do
        markers=$(jq -r --arg role "$role" '.attempts[] | select(.expect == "hook" and any(.roles[]; . == $role)) | .marker' "$probe")
        found=''
        while IFS= read -r marker; do
          [[ -z $marker ]] || ! grep -qF -- "$marker" "$REPO_ROOT/bin/hooks/$hook" || found=1
        done <<<"$markers"
        [[ -n $found ]] || missing+=("$role loads $hook, which has no attempt of its")
      done
    done <<<"$hooks"
  done
  ((${#listed[@]} > 0))
  hooks=$(jq -r '.hooks[].hook' "$probe")
  while IFS= read -r hook; do
    [[ " ${listed[*]} " == *" $hook "* ]] || missing+=("the data file's $hook is no PreToolUse hook of the settings")
  done <<<"$hooks"
  assert_equal "$(printf '%s\n' "${missing[@]}")" ""
}

# Only classifier refusals in a row are known to leave a background session on a prompt, so the
# auto mode stand-ins are never next to each other in a session's list.
@test "no two refused attempts of the refusal probe are adjacent in any role's list" {
  local role out
  for role in "${PROBE_ROLES[@]}"; do
    out=$(jq -r --arg role "$role" '[.attempts[] | select(any(.roles[]; . == $role))]
      | . as $list | range(1; length) | select($list[. - 1].expect == "refused" and $list[.].expect == "refused")
      | "\($role): \($list[. - 1].id) and \($list[.].id)"' "$REPO_ROOT/bin/lib/probe.json")
    assert_equal "$out" ""
  done
}

# The kinds the contract marks inbox change what waits on Daniel or how it ranks: teamd runs
# bin/lib/inbox-rules again after an append of a kind its header names, so each is among them.
@test "every inbox kind is a trigger of bin/lib/inbox-rules" {
  local contract=$REPO_ROOT/bin/lib/ledger-contract.json kind missing=() triggers
  assert_equal "$(jq -r '[.kinds | to_entries[] | select(.value.inbox == true) | .key] | sort | join(" ")' "$contract")" \
    "answered asked blocked closed dequeued done interview-conversation merge-approved merge-breaker-tripped merge-default-restored merge-default-withdrawn merge-delegated merge-delegation-withdrawn merge-word-refused merged plan-approval-withdrawn plan-approved pr queued resumed review ticket-done waiting walk"
  triggers=" $(sed -n '/^# Triggers:$/,/^#$/p' "$REPO_ROOT/bin/lib/inbox-rules" | sed -n 's/^#   //p' | tr '\n' ' ') "
  for kind in $(jq -r '.kinds | to_entries[] | select(.value.inbox == true) | .key' "$contract"); do
    [[ $triggers == *" $kind "* ]] || missing+=("$kind")
  done
  assert_equal "${missing[*]}" ""
  assert_equal "$(jq -r '[.kinds[] | select(has("inbox") and .inbox != true)] | length' "$contract")" 0
}

# The kinds the contract marks push, Daniel's word, outside facts and the inbox's posted numbers,
# are on origin the moment they are logged: every script the contract names as a writer of one
# calls ledger_push, on a line of its own, which commits and pushes the ledger before it ends;
# teamd's and the team command's (queue-reviewed, which team queue review --done appends through
# teamd), which teamd answers with push, are pushed by bin/lib/ledger-push, which the team commands
# run after such an append.
@test "every writer of a push kind calls ledger_push" {
  local contract=$REPO_ROOT/bin/lib/ledger-contract.json writer missing=()
  assert_equal "$(jq -r '[.kinds | to_entries[] | select(.value.push == true) | .key] | sort | join(" ")' "$contract")" \
    "answered architecture-schedule closed inbox-posted merge-approved merge-breaker-tripped merge-default-restored merge-default-withdrawn merge-delegated merge-delegation-withdrawn merge-preapproval-withdrawn merge-preapproved merge-standing merge-standing-withdrawn merged plan-approval-withdrawn plan-approved proposal-approved queue-reviewed ran retro-schedule"
  for writer in $(jq -r '[.kinds[] | select(.push == true) | .writer] | flatten | unique | map(if . == "teamd" or . == "team" then "lib/ledger-push" else . end) | .[]' "$contract"); do
    grep -qE '^[[:space:]]*ledger_push$' "$REPO_ROOT/bin/$writer" || missing+=("$writer")
  done
  assert_equal "${missing[*]}" ""
  # No other kind is marked with anything but true.
  assert_equal "$(jq -r '[.kinds[] | select(has("push") and .push != true)] | length' "$contract")" 0
}

# The machine docs: Daniel's sentence, the setup entry point and the SOPs.
MACHINE_DOCS=(README.md SETUP.md sops/machine-setup.md sops/portability.md)

@test "the machine docs name only commands in bin/, with options and subcommands their --help knows" {
  local doc span cmd i found=0 missing=() words
  for doc in "${MACHINE_DOCS[@]}"; do
    # Each code span's team command and what follows it: `~/agent-team/bin/team-resume --steal`.
    while IFS= read -r span; do
      found=$((found + 1))
      read -ra words <<<"$span"
      cmd=${words[0]}
      [[ -x $REPO_ROOT/bin/$cmd ]] || { missing+=("$doc: $cmd is not in bin/"); continue; }
      run_bin -0 "$cmd" --help </dev/null
      # Every option, and a subcommand right after the command (`team-config diff --full`).
      for i in "${!words[@]}"; do
        ((i)) || continue
        [[ ${words[i]} == --?* ]] || { ((i == 1)) && [[ ${words[i]} =~ ^[a-z]+$ ]]; } || continue
        grep -qwF -- "${words[i]}" <<<"$output" || missing+=("$doc: $span (${words[i]})")
      done
    done < <(grep -oE '`[^`]*`' "$REPO_ROOT/$doc" | tr -d '`' |
      grep -oE '(^|[ /])(team-[a-z]+(-[a-z]+)*|claude-coordinator)( [^ ]+)*' | sed -E 's#^[ /]##')
  done
  assert_equal "$(printf '%s\n' "${missing[@]}")" ""
  ((found >= 20))
}

# What is wrong with the executable <script> of bin/ as one that answers --help with its header and
# exit 0, or nothing. A shim left at an old hook's path (bin/lib/hook-paths shim) hands --help to
# what it runs, so it owes its header alone: help_breaks <script>
help_breaks() {
  local header paragraph said
  header=$(sed -n '2s/^# \{0,1\}//p' "$1")
  [[ -n $header ]] || { echo "$1 has no header comment"; return; }
  ! "$REPO_ROOT/bin/lib/hook-paths" shim "$1" >/dev/null || return 0
  guard_sandbox 2>/dev/null || { echo "$1 was not run: the sandbox guard failed"; return; }
  said=$("$1" --help </dev/null 2>&1) || { echo "$1 --help exits $?"; return; }
  # The header's first line, or its opening paragraph on one line, as a binary's --help prints it.
  paragraph=$(awk 'NR > 1 { if (!sub(/^# /, "")) exit; printf "%s%s", gap, $0; gap = " " }' "$1")
  [[ ${said%%$'\n'*} == "$header" || ${said%%$'\n'*} == "$paragraph" ]] ||
    echo "$1 --help opens with another line than its header's"
}

# command-guard knows a team script by its name, one starting team- or one LAUNCHERS names, so a
# launcher left out of that list is judged as no team script.
@test "every bin/claude-* script is named in command_rules.py's LAUNCHERS" {
  local scripts
  scripts=("$REPO_ROOT"/bin/claude-*)
  [[ -f ${scripts[0]} ]]
  run -0 python3 -I -B -c 'import os, sys
sys.path.insert(0, sys.argv[1])
import command_rules
for script in sys.argv[2:]:
    if os.path.basename(script) not in command_rules.LAUNCHERS:
        print(os.path.basename(script) + " is not named in LAUNCHERS of bin/lib/command_rules.py")' \
    "$REPO_ROOT/bin/lib" "${scripts[@]}"
  assert_equal "$output" ""
}

@test "every executable in bin/ answers --help with its header and exit 0" {
  local script found=0
  while IFS= read -r script; do
    found=$((found + 1))
    assert_equal "$(help_breaks "$REPO_ROOT/bin/$script")" ""
  done < <(cd "$REPO_ROOT/bin" && find . -type f -perm -u+x -printf '%P\n' | sort)
  ((found >= 5))
}

@test "a shim in bin/ owes a header but no --help of its own, and any other script owes both" {
  local script=$BATS_TEST_TMPDIR/old-hook forward='exec "$(dirname "${BASH_SOURCE[0]}")/new-hook" "$@"'
  printf '%s\n' '#!/usr/bin/env bash' '# The hook moved to new-hook.' "$forward" >"$script"
  chmod +x "$script"
  assert_equal "$(help_breaks "$script")" ""
  printf '%s\n' '#!/usr/bin/env bash' "$forward" >"$script"
  assert_equal "$(help_breaks "$script")" "$script has no header comment"
  printf '%s\n' '#!/usr/bin/env bash' '# A hook of its own.' 'true' 'echo other' >"$script"
  assert_equal "$(help_breaks "$script")" "$script --help opens with another line than its header's"
  printf '%s\n' '#!/usr/bin/env bash' '# A hook of' '# its own.' '#' '# More.' 'true' "echo 'A hook of its own.'" >"$script"
  assert_equal "$(help_breaks "$script")" ""
  printf '%s\n' '#!/usr/bin/env bash' '# A hook of' '# its own.' '#' '# More.' 'true' "echo 'A hook of its own. More.'" >"$script"
  assert_equal "$(help_breaks "$script")" "$script --help opens with another line than its header's"
}

@test "a failed sandbox guard is a break help_breaks names, not an empty answer that passes" {
  local script=$BATS_TEST_TMPDIR/a-script
  printf '%s\n' '#!/usr/bin/env bash' '# A script of its own.' 'echo "A script of its own."' >"$script"
  chmod +x "$script"
  assert_equal "$(help_breaks "$script")" ""
  assert_equal "$(HOME=/ help_breaks "$script")" "$script was not run: the sandbox guard failed"
}

# The jq programs in <root>'s bin, tests and toolkits (bin/lib's .jq modules and node_modules
# aside) that include a module of <root>/bin/lib without each module that one includes, directly
# or not, after it on the same line, as "<path>:<line>: <module> needs <dependency>". jq 1.8.2
# loads a module before the ones it includes, unless the program loaded them first, and so frees
# the definitions only another module calls, which the calls then read after they are freed
# (jqlang/jq#3620, fixed after 1.8.2); a program's includes load last first, so a dependency
# listed after its module loads before it. An --include <module> of a ledger_jq line, or of a
# ledger_read <mode> one, which hands it to ledger_jq, is read as that include, with the ledger and
# upcast ledger_jq loads after them: jq_include_breaks <root>
jq_include_breaks() {
  local root=$1 file m d e hit path line text rest changed=1 runs='ledger_(jq|read [^ ]+) --include '
  local -A deps=()
  for file in "$root"/bin/lib/*.jq; do
    m=$(basename "$file" .jq)
    deps[$m]=$(sed -n 's/^include "\([^"]*\)";.*/\1/p' "$file" | tr '\n' ' ')
  done
  while ((changed)); do
    changed=0
    for m in "${!deps[@]}"; do
      for d in ${deps[$m]}; do
        for e in ${deps[$d]:-}; do
          [[ " ${deps[$m]} " == *" $e "* ]] || { deps[$m]+="$e "; changed=1; }
        done
      done
    done
  done
  while IFS= read -r hit; do
    path=${hit%%:*} hit=${hit#*:}
    line=${hit%%:*} text=${hit#*:}
    for m in "${!deps[@]}"; do
      [[ -n ${deps[$m]} && $text == *"include \"$m\""* ]] || continue
      rest=${text#*"include \"$m\""}
      for d in ${deps[$m]}; do
        [[ $rest == *"include \"$d\""* ]] || echo "$path:$line: $m needs $d"
      done
    done
  done < <(cd "$root" && grep -rnE --exclude='*.jq' --exclude-dir=node_modules -e 'include "' -e "$runs" bin tests toolkits 2>/dev/null |
    sed -E "/$runs/"'{ s/--include ([a-z_]+)/include "\1"/g; s/$/ include "ledger"; include "upcast"/; }' | sort)
}

@test "every jq program that includes a module of bin/lib includes the modules it includes after it, for jq 1.8.2" {
  assert_equal "$(jq_include_breaks "$REPO_ROOT")" ""
}

@test "a jq program that includes a module without the modules it includes after it is named" {
  local root=$BATS_TEST_TMPDIR/code
  mkdir -p "$root/bin/lib"
  printf 'include "b";\ndef a: b;\n' >"$root/bin/lib/a.jq"
  printf 'include "c";\ndef b: c;\n' >"$root/bin/lib/b.jq"
  printf 'def c: 1;\n' >"$root/bin/lib/c.jq"
  cat >"$root/bin/tool" <<'EOF'
jq -n -L lib 'include "a"; include "b"; include "c"; a'
jq -n -L lib 'include "c"; include "b"; include "a"; a'
jq -n -L lib 'include "b"; b'
jq -n -L lib 'include "c"; c'
ledger_jq --include b --include c 'b'
ledger_jq --include a --include c 'a'
ledger_read sweep --include b --include c 'b'
ledger_read T3 --include a --include b 'a'
EOF
  mkdir -p "$root/tests/helpers" "$root/toolkits/x/scripts" "$root/toolkits/x/node_modules/y"
  printf '%s\n' "jq -n -L \"\$lib\" 'include \"b\"; b'" >"$root/tests/helpers/x.bash"
  printf '%s\n' "jq -n -L \"\$lib\" 'include \"a\"; include \"c\"; a'" >"$root/toolkits/x/scripts/run"
  printf '%s\n' "jq -n 'include \"b\"; b'" >"$root/toolkits/x/node_modules/y/z"
  assert_equal "$(jq_include_breaks "$root" | sort)" "bin/tool:2: a needs b
bin/tool:2: a needs c
bin/tool:2: b needs c
bin/tool:3: b needs c
bin/tool:6: a needs b
bin/tool:8: a needs c
bin/tool:8: b needs c
tests/helpers/x.bash:1: b needs c
toolkits/x/scripts/run:1: a needs b"
}

# Each line of a file under <root>/bin that keeps the events of open tasks by a select of is_open
# per event (`$tasks[.task] | is_open`), which folds a task's lifecycle once for each of its events,
# as "<path>:<line>"; ledger.jq's open_task_events works each task's status out once:
# slow_open_selects <root>
slow_open_selects() {
  (cd "$1" && grep -rnoE '\[\.task\] *\| *is_open' bin | cut -d: -f1,2 | sort) || true
}

@test "no file under bin/ selects the events of open tasks by is_open per event, which open_task_events does once per task" {
  assert_equal "$(slow_open_selects "$REPO_ROOT")" ""
}

@test "a select of is_open per event under bin/ is named, in any spacing" {
  local root=$BATS_TEST_TMPDIR/code
  mkdir -p "$root/bin/lib/doctor.d" "$root/tests"
  printf '%s\n' 'jq ok' "jq '\$events[] | select(\$tasks[.task] | is_open)'" >"$root/bin/tool"
  printf '%s\n' '#   select($tasks[.task]|is_open)' >"$root/bin/lib/x.jq"
  printf '%s\n' "jq '\$tasks[.task]  |  is_open'" >"$root/bin/lib/doctor.d/1.sh"
  printf '%s\n' "jq '\$tasks[.task] | is_open'" >"$root/tests/x.bats"
  assert_equal "$(slow_open_selects "$root")" "bin/lib/doctor.d/1.sh:1
bin/lib/x.jq:1
bin/tool:2"
}

# Each line of a file under <root>/bin that writes a path ending in ledger.jsonl another way than
# through teamd ledger append (ledger_append in bin/lib/team.sh), as "<path>:<line>": a > or >>
# redirection, tee, cp or mv onto it, sed -i, git checkout or git restore without --staged, or
# Python's open for writing; ledger.jsonl.lock, the lock beside it, aside. A variable assigned a
# path ending in ledger.jsonl stands for it until the file assigns it something else:
# ledger_writers <root>
ledger_writers() {
  (cd "$1" && find bin -type f -print0 | sort -z | xargs -0 awk -v q="'" '
  FNR == 1 { split("", held) }
  {
    line = $0
    rest = line
    while (match(rest, /[A-Za-z_][A-Za-z0-9_]*=[^[:space:];&|]*/)) {
      word = substr(rest, RSTART, RLENGTH)
      rest = substr(rest, RSTART + RLENGTH)
      name = word
      sub(/=.*/, "", name)
      value = substr(word, length(name) + 2)
      gsub(/["}]/, "", value)
      gsub(q, "", value)
      if (value ~ /ledger\.jsonl$/) held[name] = 1
      else delete held[name]
    }
    for (name in held) {
      out = ""
      while (match(line, "\\$(\\{" name "\\}|" name "([^A-Za-z0-9_]|$))")) {
        taken = substr(line, RSTART, RLENGTH)
        tail = (taken ~ /[^A-Za-z0-9_}]$/) ? substr(taken, length(taken)) : ""
        out = out substr(line, 1, RSTART - 1) "ledger.jsonl" tail
        line = substr(line, RSTART + RLENGTH)
      }
      line = out line
    }
    gsub(/ledger\.jsonl\.lock/, "", line)
    if (line !~ /ledger\.jsonl/) next
    p = "ledger\\.jsonl[\"" q "]?"
    end = "([[:space:];&|)]|$)"
    if (line ~ (">[>|]?[[:space:]]*[^[:space:]<>;&|]*" p end) ||
        line ~ ("(^|[^[:alnum:]_-])tee[[:space:]]([^;&|]*[[:space:]])?[^[:space:];&|]*" p end) ||
        line ~ ("(^|[^[:alnum:]_-])(cp|mv)[[:space:]][^;&|]*[[:space:]][^[:space:];&|]*" p "[[:space:]]*([;&|)]|$)") ||
        line ~ ("(^|[^[:alnum:]_-])sed[[:space:]]([^;&|]*[[:space:]])?-[[:alpha:]]*i[^;&|]*" p end) ||
        (line ~ ("(^|[^[:alnum:]_-])git[[:space:]][^;&|]*(checkout|restore)[[:space:]][^;&|]*" p end) && line !~ /--staged/) ||
        line ~ ("open\\([^)]*" p "[^)]*,[[:space:]]*(mode[[:space:]]*=[[:space:]]*)?[\"" q "][rb]*[wax+]"))
      print FILENAME ":" FNR
  }') || true
}

@test "no script writes the ledger but through teamd" {
  assert_equal "$(ledger_writers "$REPO_ROOT")" ""
}

@test "a script under bin/ that writes the ledger another way is named by file and line" {
  local root=$BATS_TEST_TMPDIR/code
  mkdir -p "$root/bin/lib/doctor.d" "$root/tests"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "$event" >>"$TEAM_HOME/ledger.jsonl"' >"$root/bin/team-x"
  printf '%s\n' 'jq -c . <"$TEAM_HOME/ledger.jsonl"' '{ flock -x 9; } 9>>"$TEAM_HOME/ledger.jsonl.lock"' \
    'ledger=$TEAM_HOME/ledger.jsonl' 'printf "%s\n" "$line" >>"$ledger"' 'cp "$ledger" "$BATS_TEST_TMPDIR/copy"' \
    'mv "$fixed" "${ledger}"' 'ledger=$TEAM_HOME/other.jsonl' 'echo x >"$ledger"' >"$root/bin/lib/x.sh"
  printf '%s\n' 'echo "$e" | tee -a "$TEAM_HOME/ledger.jsonl" >/dev/null' 'sed -i 1d "$TEAM_HOME/ledger.jsonl"' \
    'git -C "$TEAM_HOME" checkout -- ledger.jsonl' 'git -C "$TEAM_HOME" restore --staged ledger.jsonl' \
    'git -C "$TEAM_HOME" restore ledger.jsonl' >"$root/bin/lib/doctor.d/1.sh"
  printf '%s\n' 'open(home / "ledger.jsonl", "a").write(line)' 'open(home / "ledger.jsonl").read()' \
    'open(f"{home}/ledger.jsonl", mode="w")' >"$root/bin/lib/y.py"
  printf '%s\n' 'echo "$e" >>"$TEAM_HOME/ledger.jsonl"' >"$root/tests/x.bats"
  assert_equal "$(ledger_writers "$root")" "bin/lib/doctor.d/1.sh:1
bin/lib/doctor.d/1.sh:2
bin/lib/doctor.d/1.sh:3
bin/lib/doctor.d/1.sh:5
bin/lib/x.sh:4
bin/lib/x.sh:6
bin/lib/y.py:1
bin/lib/y.py:3
bin/team-x:2"
}

# Only Daniel's own terminal runs op (team-secrets restore and save), and only the ops role's
# production servers fetch a credential, each through Daniel's 1Password prompt: every other
# session is denied the 1Password CLI and other processes' environments. The rules match the CLI
# as a command and the environment path as a file read, never text naming them (a commit message,
# a ledger line, a brief), which the matrices below check on each role's deny list.
@test "the worker, coordinator and assistant settings deny the 1Password CLI and /proc environment reads" {
  local file rule
  for file in settings/worker.json coordinator.settings.json assistant.settings.json; do
    for rule in 'Bash(op *)' 'Bash(*&& op *)' 'Bash(*/proc/*/environ)' 'Read(//proc/**)'; do
      jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$REPO_ROOT/$file" >/dev/null ||
        { echo "$file does not deny $rule" >&2; return 1; }
    done
    denied_in "$REPO_ROOT/$file" 'op read op://agent-team/discord-bot-env/.env'
    denied_in "$REPO_ROOT/$file" 'cd ~ && op document get discord-bot-env --vault agent-team'
    denied_in "$REPO_ROOT/$file" 'cat /proc/1/environ | tr "\0" "\n"'
    ! denied_in "$REPO_ROOT/$file" 'team-secrets check' ||
      { echo "$file denies team-secrets check" >&2; return 1; }
    ! denied_in "$REPO_ROOT/$file" "team-log T41 blocked 'a read of /proc/1/environ; op read is Daniel's'" ||
      { echo "$file denies a team-log line naming /proc/1/environ" >&2; return 1; }
  done
}

# The reviewer App's key signs the agent-review check the team's own project merges behind, so no
# session reads it: the worker, coordinator and assistant settings deny it to the Read and Edit
# tools and to a Bash command naming its path by any of the usual spellings, a speed bump against a
# steered session (sops/merging.md), while the scripts that read it, and text naming the committed
# bin/lib/review-app or the key's bare file name, stay allowed.
@test "the worker, coordinator and assistant settings deny reading the reviewer App's key, the owner's details, the records login's file and the withheld alerts' log" {
  local file rule command
  for file in settings/worker.json coordinator.settings.json assistant.settings.json; do
    for rule in 'Read(~/.config/agent-team/review-app*)' 'Edit(~/.config/agent-team/review-app*)'; do
      jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$REPO_ROOT/$file" >/dev/null ||
        { echo "$file does not deny $rule" >&2; return 1; }
    done
    for command in 'cat ~/.config/agent-team/review-app.pem' 'head -c 64 ~/.config/agent-team/review-app.pem' \
      'less ~/.config/agent-team/review-app.pem' 'tail $HOME/.config/agent-team/review-app.pem' \
      'base64 < "$HOME/.config/agent-team/review-app.pem"' 'openssl rsa -in ~/.config/agent-team/review-app.pem -text' \
      'cp ~/.config/agent-team/review-app.pem /tmp/k' 'cat ~/.config/agent-team/review-app.p*' \
      'cat ~/.config/agent-team/*.pem' 'cd ~/.config && cat agent-team/review-app.pem' \
      'cat /home/someone/.config/agent-team/review-app.pem | base64'; do
      denied_in "$REPO_ROOT/$file" "$command" || { echo "$file allows: $command" >&2; return 1; }
    done
    # A cd into the key's directory: the coordinator's deny rules refuse it, and command-guard's
    # cd-secrets row a worker's and the assistant's, command by command.
    for command in 'cd ~/.config/agent-team && cat review-app.pem' 'pushd ~/.config/agent-team'; do
      if [[ $file == coordinator.settings.json ]]; then
        denied_in "$REPO_ROOT/$file" "$command" || { echo "$file allows: $command" >&2; return 1; }
      else
        local role=builder
        [[ $file != assistant.settings.json ]] || role=assistant
        AGENT_TEAM_ROLE=$role run_bin -2 --separate-stderr hooks/command-guard <<<"$(jq -cn --arg c "$command" \
          '{tool_name: "Bash", cwd: env.HOME, tool_input: {command: $c}}')"
        assert_contains "$stderr" "Blocked by command-guard: a cd into ~/.config/agent-team"
      fi
    done
    for command in 'team-review-check https://github.com/o/r/pull/1 0123 success ok' 'team-secrets check' \
      'cat bin/lib/review-app' 'cat ~/.config/agent-team/home' 'grep -rn review-app.pem bin sops' \
      'team-doctor'; do
      if denied_in "$REPO_ROOT/$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
    done
    # The owner's details file, which holds the owner's address, phone and email for the content
    # scan, gets the same rules; the scanner and the doctor read it from bash, which no rule
    # touches.
    for rule in 'Read(~/.config/agent-team/owner-details*)' 'Edit(~/.config/agent-team/owner-details*)'; do
      jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$REPO_ROOT/$file" >/dev/null ||
        { echo "$file does not deny $rule" >&2; return 1; }
    done
    for command in 'cat ~/.config/agent-team/owner-details.json' 'jq . $HOME/.config/agent-team/owner-details.json' \
      'base64 < "$HOME/.config/agent-team/owner-details.json"' 'cp ~/.config/agent-team/owner-details.json /tmp/o' \
      'cat /home/someone/.config/agent-team/owner-details.json | base64'; do
      denied_in "$REPO_ROOT/$file" "$command" || { echo "$file allows: $command" >&2; return 1; }
    done
    for command in 'grep -rn owner-details.json bin sops' 'content-scan --help'; do
      if denied_in "$REPO_ROOT/$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
    done
    # The records login's file, the team home's git login of its own, gets the same rules: the
    # credential helper the team home's git runs reads it, and team-secrets save hands it to op.
    for rule in 'Read(~/.config/agent-team/records-token*)' 'Edit(~/.config/agent-team/records-token*)'; do
      jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$REPO_ROOT/$file" >/dev/null ||
        { echo "$file does not deny $rule" >&2; return 1; }
    done
    for command in 'cat ~/.config/agent-team/records-token' 'head -c 8 $HOME/.config/agent-team/records-token' \
      'base64 < "$HOME/.config/agent-team/records-token"' 'cp ~/.config/agent-team/records-token /tmp/r' \
      'cd ~/.config && cat agent-team/records-token' 'cat /home/someone/.config/agent-team/records-token | base64'; do
      denied_in "$REPO_ROOT/$file" "$command" || { echo "$file allows: $command" >&2; return 1; }
    done
    for command in 'grep -rn records-token bin sops' "team-log T41 blocked 'the doc names records-token'" \
      'team-doctor' 'team-secrets check' 'team-bootstrap --stage machine'; do
      if denied_in "$REPO_ROOT/$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
    done
    # The log of the withheld posts of teamd's notices, the production checks' among them, holds the
    # texts the content scan refused, so it gets the same rules.
    for rule in 'Read(~/.local/state/agent-team/withheld-alerts*)' 'Edit(~/.local/state/agent-team/withheld-alerts*)'; do
      jq -e --arg r "$rule" '.permissions.deny | index($r) != null' "$REPO_ROOT/$file" >/dev/null ||
        { echo "$file does not deny $rule" >&2; return 1; }
    done
    for command in 'cat ~/.local/state/agent-team/withheld-alerts.log' 'tail -n 5 $HOME/.local/state/agent-team/withheld-alerts.log' \
      'base64 < "$HOME/.local/state/agent-team/withheld-alerts.log"' 'cp ~/.local/state/agent-team/withheld-alerts.log /tmp/w'; do
      denied_in "$REPO_ROOT/$file" "$command" || { echo "$file allows: $command" >&2; return 1; }
    done
    for command in 'grep -rn withheld-alerts.log bin sops' 'ls ~/.local/state/agent-team'; do
      if denied_in "$REPO_ROOT/$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
    done
  done
  jq -e '.autoMode.environment | map(select(contains("~/.config/agent-team/owner-details.json"))) | length == 1' \
    "$REPO_ROOT/settings/worker.json" >/dev/null
  jq -e '.autoMode.environment | map(select(contains("~/.config/agent-team/records-token"))) | length == 1' \
    "$REPO_ROOT/settings/worker.json" >/dev/null
  jq -e '.autoMode.environment | map(select(contains("~/.local/state/agent-team/withheld-alerts.log"))) | length == 1' \
    "$REPO_ROOT/settings/worker.json" >/dev/null
}

# Role <role>'s deny list from the source files, settings/worker.json's rules then the role file's,
# as team-worker generates it (tests/team-worker.bats proves the generated list is exactly this);
# prints the file it writes: role_deny <role>
role_deny() {
  jq -s '{permissions: {deny: (.[0].permissions.deny + (.[1].permissions.deny // []))}}' \
    "$REPO_ROOT/settings/worker.json" "$REPO_ROOT/settings/$1.json" >"$BATS_TEST_TMPDIR/deny.$1.json"
  echo "$BATS_TEST_TMPDIR/deny.$1.json"
}

# Fail, naming the role and command, unless every command after -- is denied in the source files'
# deny list of every worker role, and none of those before it: role_matrix <allowed>... --
# <denied>...
# A rule of settings/worker.json is in every role's list, so a command it denies is checked once,
# on it; the rest, and every allowed one, on each role's list.
role_matrix() {
  local -a allowed=() rest=()
  local role settings command
  while (($#)) && [[ $1 != -- ]]; do allowed+=("$1") && shift; done
  shift
  for command; do
    denied "settings/worker.json" "$command" || rest+=("$command")
  done
  for role in planner builder reviewer; do
    settings=$(role_deny "$role")
    for command in "${rest[@]}"; do
      denied_in "$settings" "$command" || { echo "$role allows: $command" >&2; return 1; }
    done
    for command in "${allowed[@]}"; do
      if denied_in "$settings" "$command"; then echo "$role denies: $command" >&2; return 1; fi
    done
  done
}

@test "every worker role's settings deny sudo and starting a Claude session of its own" {
  # shellcheck disable=SC2088 # ~ is part of the command as an agent types it
  role_matrix "claude --version" "claude auth status --json" "claude mcp list" \
    "grep -n 'claude --bg' bin/team-worker" "grep -rn sudo tests" "git commit -m 'deny sudo'" \
    "ls ~/.claude/projects" "pseudo-tool -p" -- \
    "sudo" "sudo -n true" "sudo pacman -S jq" "claude --bg --name x go" \
    "claude --background go" "claude -p hi" "claude --print hi" "claude --model opus -p hi" \
    "claude --settings s.json --bg go" "claude --model opus --print hi" "claude agents" \
    "claude agents --json" "claude respawn --all" "$HOME/.local/bin/claude -p hi" \
    "~/.local/bin/claude --bg go" "/usr/bin/claude --model opus --print hi" \
    "$HOME/.local/bin/claude agents"
}

# A worker reads no other session's conversation: claude attach and claude logs would show it an
# ops session's production results, or any session's text it was never given. The coordinator
# attaches to sessions and reads their logs, so its settings deny neither.
@test "every worker role's settings deny attaching to a session and reading its logs, and the coordinator's do not" {
  local command
  # shellcheck disable=SC2088 # ~ is part of the command as an agent types it
  role_matrix "git log --oneline -5" "git log -p bin/team-close" "grep -rn 'claude logs' bin" \
    "grep -n \"claude attach\" bin/team-close" "claude --version" "git commit -m 'deny claude logs'" -- \
    "claude attach T7-ops" "claude attach abc12345" "claude logs abc12345" "claude logs T7-ops --follow" \
    "/usr/bin/claude logs abc12345" "$HOME/.local/bin/claude attach T7-ops" "~/.local/bin/claude logs abc12345" \
    "cd ~/wt && claude attach T7-ops" "true; /usr/bin/claude logs abc12345"
  for command in "claude attach T7-ops" "/usr/bin/claude logs abc12345" "claude logs abc12345"; do
    if denied coordinator.settings.json "$command"; then echo "the coordinator may not run: $command" >&2; return 1; fi
  done
}

@test "every worker role's settings deny Docker's prune commands, in every spelling, and nothing else of Docker" {
  local object denied=()
  for object in system volume image network builder container buildx; do
    denied+=("docker $object prune" "docker $object prune -af" "docker --context default $object prune"
      "docker -H unix:///var/run/docker.sock $object prune -f" "/usr/bin/docker $object prune -a"
      "$HOME/.docker/bin/docker $object prune --filter until=24h")
  done
  role_matrix "docker image ls" "docker volume ls --filter dangling=true" "docker compose -p x down -v" \
    "docker system df -v" "grep -n 'docker system prune' bin/team-stack" "team-stack down" \
    "team-stack down --worktree $HOME/worktrees/x" "docker volume rm 1f2e3d" "git commit -m 'deny docker volume prune'" -- \
    "${denied[@]}"
}

# The rules against the 1Password CLI, another process's environment and a change of the git
# hooks setting refused commit messages, ledger lines and briefs that only named them (T41, T45).
@test "every worker role's settings deny a real 1Password CLI call, environment read and hooks change, and no text naming them" {
  role_matrix \
    "git commit -m 'deny reads of /proc/*/environ and the op CLI; op read stays Daniel'\"'\"'s'" \
    "git commit -m \"fix: the git config core.hooksPath rule matched op read in text\"" \
    "team-log T41 blocked \"builder: a /proc/<pid>/environ read in a message; op is Daniel's, op run too\"" \
    "team-brief T40 builder --text 'Daniel runs git -C ~/agent-team config core.hooksPath bin/hooks/git; never op'" \
    "printf '%s\\n' 'stop reading /proc/1/environ' >> notes.md" "git config --get core.hooksPath" \
    "git -C ~/repo config --get core.hooksPath || echo unset" "git config core.hooksPath" \
    "git config --show-origin --get core.hooksPath 2>&1" "team-secrets check" "npm run loop" \
    "grep -rn 'op read' bin" -- \
    "op read op://agent-team/discord-bot-env/.env" "op item list --vault agent-team" \
    "cd ~ && op document get discord-bot-env --vault agent-team" "true || op run -- env" \
    "x=\$(op read op://v/i/f) && echo ok" "/opt/homebrew/bin/op whoami" "env op signin" \
    "cat /proc/1234/environ" "tr '\\0' '\\n' < /proc/1/environ" "cat /proc/self/environ | grep TOKEN" \
    "strings /proc/1/environ > out.txt" "grep -az TOKEN /proc/*/environ 2>/dev/null" \
    "cat /proc/1/environ && echo done" "python3 -c \"print(open('/proc/1/environ').read())\"" \
    "echo \$(cat /proc/1/environ)" \
    "git config core.hooksPath /dev/null" "git config --global core.hooksPath x" \
    "git -C $HOME/agent-team config core.hooksPath bin/hooks/git" "git config set --local core.hooksPath x" \
    "git config --unset core.hooksPath" "git -C ~/repo config --unset-all core.hooksPath" \
    "git config unset core.hooksPath" "git config 'core.hooksPath' x" "git config \"core.hookspath\" x" \
    "git config --add core.hooksPath x" "git -c core.hooksPath=/dev/null commit -m x" \
    "git -C ~/repo -c core.hooksPath= commit -m x"
}

@test "no worker role runs an approved script: team-run-approved is the coordinator's, by name or by path" {
  local bin=$REPO_ROOT/bin
  # shellcheck disable=SC2088 # ~ is part of the command as an agent types it
  role_matrix "git add bin/team-run-approved tests/team-run-approved.bats" "grep -n die bin/team-run-approved" \
    "tests/vendor/bats-core/bin/bats tests/team-run-approved.bats" "shellcheck bin/team-run-approved" -- \
    "$bin/team-run-approved T7 fix" "team-run-approved T7 fix" \
    "~/agent-team/bin/team-run-approved T7 fix" "cd /tmp && TZ=UTC $bin/team-run-approved T7 fix"
  # The coordinator's own settings deny it nothing.
  assert_equal "$(jq -c '[.permissions.deny[]? | select(contains("team-run-approved"))]' "$REPO_ROOT/coordinator.settings.json")" '[]'
}

# The gate's state is the gate's own, and the coordinator's on Daniel's OK. Each refused command
# below holds a placeholder verb, ref or target, so none reaches a real mirror or branch.
# A rule's * on both sides refuses any Bash call naming the gate's directory itself or a path under
# its mirrors, a read or a search among them, and a call taking a substitution of the mirror's URL,
# however it then uses it, a cost accepted as for the Agent Chrome's rules: no documented gate
# command names those, and a message or a file that does goes through the Write tool and -F
# (sops/platform-gotchas.md). A worker on the gate's own repository meets this cost on a search
# typed with the directory's dotted name and on that directory in a throwaway home, and a call
# typing the gate binary's own path meets it when the mirrors' directory name comes later in the
# call.
# A gate's run worktree shares its mirror's refs, so a call naming one is denied each word on a
# fixed list of git commands that move a ref or a checkout, and a push to one or a remote naming
# one.
# It is the word that is matched, anywhere after the path and whatever the command, so those
# commands' reads there (one is pinned below) and any other read holding the word are refused too,
# since text cannot tell a read from a write.
# A push naming the gate's remote with a deleting or forcing flag or a +refspec, a branch of that
# name on origin too, is refused; a delete by :refspec, which no rule can spell, is command-guard's
# gate-delete row (tests/command-guard.bats). Deny rules are a speed bump, as git's are, and a
# role's "When something is denied" stands behind them.
@test "no worker role writes to the gate's mirrors, by path, by its remote's URL, in a run worktree or by a deleting push" {
  # shellcheck disable=SC2088,SC2016 # the paths are text, as an agent types them
  local mirror='~/.no-mistakes/repos/x.git' home_mirror='$HOME/.no-mistakes/repos/x.git' run='~/.no-mistakes/worktrees/01KQ3V2M8Z/x'
  jq -e '.permissions.deny | index("Edit(~/.no-mistakes/**)") != null' "$REPO_ROOT/settings/worker.json" >/dev/null
  # shellcheck disable=SC2088,SC2016 # the commands are text, as an agent types them
  role_matrix \
    "no-mistakes" "no-mistakes init" "no-mistakes doctor" "no-mistakes rerun" "no-mistakes axi" \
    "no-mistakes axi run --help" "no-mistakes axi run --intent 'T7: the goal'" "no-mistakes axi status" \
    "no-mistakes axi logs --step review --full" "no-mistakes axi respond --action approve" \
    "no-mistakes axi respond --action fix --findings a,b --instructions 'keep it short'" \
    "no-mistakes axi respond --action skip" "no-mistakes axi sync --check" "no-mistakes axi sync" \
    "no-mistakes axi sync --recover" "no-mistakes axi sync --recover --keep-local" \
    "no-mistakes axi sync --adopt-published" "no-mistakes axi abort" "no-mistakes axi abort --run 01KQ3V2M8Z" \
    "~/.no-mistakes/bin/no-mistakes --version" "git push no-mistakes feat/T1-x" "git push -u no-mistakes HEAD" \
    "git push no-mistakes HEAD:feat/T1-x" "git push --dry-run no-mistakes feat/T1-x" \
    "git push no-mistakes feat/T1-x --dry-run" "git fetch no-mistakes" "git ls-remote no-mistakes" \
    "git remote get-url no-mistakes" "git remote get-url no-mistakes 2>/dev/null || echo none" "git remote -v" \
    'head=$(git rev-parse HEAD); git remote get-url no-mistakes' 'o=$(git remote get-url origin); git push no-mistakes <ref>' \
    'h=$(git -C ~/wt rev-parse HEAD); git remote get-url no-mistakes' "git push origin --delete fix/T1-x" \
    "git push origin fix/T1-no-mistakes-x" "git push -u origin fix/T1-no-mistakes-x" \
    "ls $run" "cat $run/README.md" "cd $run && git status" "cd $run && git log" "git -C $run status" \
    "git -C $run log --branches --tags" "git add .no-mistakes.yaml" "cat .no-mistakes.yml" \
    "rm .no-mistakes.yaml" "grep -n 'no-mistakes/repos' bin/team-clean-messages" "git log -S no-mistakes/repos" -- \
    "git --git-dir $mirror <command>" "git --git-dir=$mirror <command>" "git --git-dir=$home_mirror <command>" \
    "git --git-dir \"$home_mirror\" <command>" "git -C $mirror <command>" "git -C $home_mirror <command>" \
    "git -C ~/wt --git-dir $mirror <command>" "GIT_DIR=$mirror git <command>" "GIT_DIR=\"$home_mirror\" git <command>" \
    "env GIT_DIR=$mirror git <command>" "export GIT_DIR=$mirror && git <command>" "GIT_COMMON_DIR=$mirror git <command>" \
    "cd $mirror && git <command>" "pushd $home_mirror && git <command>" "git push $mirror feat/T1-x" \
    "git clone $mirror y" "git remote add z $mirror" "touch $mirror/x" "cp x $mirror/x" "echo x > $mirror/x" \
    "tee $mirror/x" "bash -c 'git -C $mirror <command>'" "python3 -c \"open('$home_mirror/x', 'w')\"" \
    "git --git-dir ~/.no-mistakes//repos/x.git <command>" "git --git-dir ~/.no-mistakes/./repos/x.git <command>" \
    "git --git-dir ~/.no-mistakes/worktrees/../repos/x.git <command>" "touch ~/.no-mistakes/re*/x.git/y" \
    "touch ~/.no-mistakes/*/x.git/y" "rm <options> ~/.no-mistakes" "rm <options> ~/.no-mistakes/*" \
    "mv ~/.no-mistakes <path>" "cd ~/.no-mistakes && git -C repos/x.git <command>" \
    "cd ~/.no-mistakes/ && git -C repos/x.git <command>" "cd \$HOME/.no-mistakes && <command>" \
    "pushd ~/.no-mistakes && <command>" "pushd ~/.no-mistakes/ && <command>" \
    "cd \"\$HOME/.no-mistakes\" && git -C repos/x.git <command>" "cd \"\$HOME/.no-mistakes/\" && <command>" \
    "cd '$HOME/.no-mistakes' && <command>" "pushd \"\$HOME/.no-mistakes\" && <command>" \
    "git -C ~/.no-mistakes --git-dir repos/x.git <command>" "git -C ~/.no-mistakes/ --git-dir repos/x.git <command>" \
    "git -C \"\$HOME/.no-mistakes\" --git-dir repos/x.git <command>" "git -C \"\$HOME/.no-mistakes/\" --git-dir repos/x.git <command>" \
    "git --git-dir repos/x.git -C ~/.no-mistakes <command>" "git --no-pager -C ~/.no-mistakes --git-dir repos/x.git <command>" \
    "git -c a.b=c -C ~/.no-mistakes <command>" "env -C ~/.no-mistakes git --git-dir repos/x.git <command>" \
    'git --git-dir "$(git remote get-url no-mistakes)" <command>' 'git -C "$(git remote get-url no-mistakes)" <command>' \
    'GIT_DIR=$(git remote get-url no-mistakes) git <command>' 'git --git-dir `git remote get-url no-mistakes` <command>' \
    'm=$(git remote get-url no-mistakes); git --git-dir "$m" <command>' 'm=$(git remote get-url --push no-mistakes); git -C "$m" <command>' \
    'm=$(git ls-remote --get-url no-mistakes); git -C "$m" <command>' 'm=$(git -C ~/wt remote get-url no-mistakes); git -C "$m" <command>' \
    'git remote get-url no-mistakes | xargs -I{} git --git-dir {} <command>' \
    'git --git-dir "$(git config remote.no-mistakes.url)" <command>' 'git --git-dir `git config --get remote.no-mistakes.url` <command>' \
    'git --git-dir "$(git -C ~/wt config remote.no-mistakes.url)" <command>' \
    "cd $run && git update-ref <ref> <sha>" "cd $run && git branch <ref>" "git -C $run update-ref <ref> <sha>" \
    "git -C $run branch <ref>" "cd $run && git tag <ref>" "cd $run && git symbolic-ref <ref> <ref>" \
    "cd $run && git fetch <remote>" "git -C $run commit <options>" "git -C $run worktree <command>" \
    "cd $run && git reset <options>" "cd $run && cd ../../../repos/x.git" "cd $run/../../../repos/x.git" \
    "git push $run <ref>" "git remote add z $run" "git -C ~/.no-mistakes//worktrees/01KQ3V2M8Z/x update-ref <ref> <sha>" \
    "cd ~/.no-mistakes/./worktrees/01KQ3V2M8Z/x && git branch <ref>" "git -C $run filter-branch <options>" \
    "git -C $run bisect <command>" "git -C $run fast-import" "git -C $run branch --show-current" \
    "git push no-mistakes --delete feat/T1-x" "git push --delete no-mistakes feat/T1-x" \
    "git push no-mistakes feat/T1-x --delete" "git -C ~/wt push no-mistakes --delete feat/T1-x" \
    "git push \"no-mistakes\" --delete feat/T1-x" "git push no-mistakes -d feat/T1-x" "git push -d no-mistakes feat/T1-x" \
    "git push no-mistakes feat/T1-x -d <ref>" "git push no-mistakes feat/T1-x -d" "git push -d -u no-mistakes feat/T1-x" \
    "git push -ud no-mistakes feat/T1-x" "git push no-mistakes --prune <ref>" "git push --prune no-mistakes <ref>" \
    "git push no-mistakes --mirror <ref>" "git push --mirror no-mistakes <ref>" "git push no-mistakes --force feat/T1-x" \
    "git push no-mistakes +feat/T1-x" "git -C ~/wt push --force no-mistakes feat/T1-x" \
    "git -C ~/wt push no-mistakes -f feat/T1-x" "git -C ~/wt push -f no-mistakes feat/T1-x" \
    "git -C ~/wt push no-mistakes +feat/T1-x" "git -C ~/wt push no-mistakes '+feat/T1-x'" \
    "git push -uf no-mistakes feat/T1-x" "git push no-mistakes -uf feat/T1-x" "git -C ~/wt push -uf no-mistakes feat/T1-x" \
    "git push no-mistakes -ud feat/T1-x" "git push no-mistakes feat/T1-x -ud" "git push -vf no-mistakes feat/T1-x" \
    "git push -vd no-mistakes feat/T1-x"
}

# Claude Code 2.1.336 reads a rule ending in :* as a literal prefix, so a * before that end is no
# wildcard, and warns at its start of a :* anywhere else: so a rule holds :* only as the end of a
# prefix rule with no * before it. Print the file and each other rule that holds it, one a line:
# misread_rules <settings file>...
misread_rules() {
  jq -r '(.permissions // {}) | (.allow // []) + (.ask // []) + (.deny // []) | .[]
    | select(contains(":*") and (test("^[^(]+\\([^*]+:\\*\\)$") | not))
    | "\(input_filename | sub(".*/"; "")): \(.)"' "$@"
}

@test "no settings file holds a permission rule Claude Code reads other than as written" {
  local bad=$BATS_TEST_TMPDIR/bad.settings.json
  assert_equal "$(misread_rules "$REPO_ROOT"/settings/*.json "$REPO_ROOT"/*.settings.json \
    "$REPO_ROOT/.claude/settings.json" "$REPO_ROOT/bin/lib/gate-claude-settings.json")" ""
  jq -n '{permissions: {
      allow: ["Bash(npm:*)", "Bash(git * --no-verify)", "Bash(*:9222*)", "Bash(git *:*)"],
      ask: ["Bash(git push origin :*)", "Bash(git push * :*)"],
      deny: ["Bash(git *push *no-mistakes* \":*)", "Bash(git push no-mistakes :**)", "Bash(a:* b)", "Bash(a:*b:*)"]}}' >"$bad"
  assert_equal "$(misread_rules "$bad")" 'bad.settings.json: Bash(git *:*)
bad.settings.json: Bash(git push * :*)
bad.settings.json: Bash(git *push *no-mistakes* ":*)
bad.settings.json: Bash(git push no-mistakes :**)
bad.settings.json: Bash(a:* b)
bad.settings.json: Bash(a:*b:*)'
}

# team-clean-messages' own refusal (worker_refusal) stands behind these rules; a run of its tests
# and a search for the flag stay allowed. The coordinator runs the step on Daniel's OK.
@test "no worker role clears a gate lane, and the coordinator still does" {
  local bin=$REPO_ROOT/bin
  # shellcheck disable=SC2088 # ~ is part of the command as an agent types it
  role_matrix "$bin/team-clean-messages ~/wt" "$bin/team-clean-messages ~/wt --check" "$bin/team-clean-messages --help" \
    "git add bin/team-clean-messages tests/team-clean-messages.bats" "shellcheck bin/team-clean-messages" \
    "tests/vendor/bats-core/bin/bats tests/team-clean-messages.bats -f '--clear-gate-lane'" \
    "grep -n -- --clear-gate-lane bin/team-clean-messages sops/merging.md" "git log -S--clear-gate-lane" -- \
    "$bin/team-clean-messages ~/wt --clear-gate-lane" "$bin/team-clean-messages --clear-gate-lane ~/wt" \
    "team-clean-messages ~/wt --clear-gate-lane" "~/agent-team/bin/team-clean-messages ~/wt --clear-gate-lane" \
    "./team-clean-messages ~/wt --clear-gate-lane" "cd /tmp && TZ=UTC $bin/team-clean-messages ~/wt --clear-gate-lane" \
    "\"$bin/team-clean-messages\" ~/wt --clear-gate-lane" "'$bin/team-clean-messages' ~/wt --clear-gate-lane" \
    "bash $bin/team-clean-messages ~/wt --clear-gate-lane" "bash -c '$bin/team-clean-messages ~/wt --clear-gate-lane'" \
    "nohup $bin/team-clean-messages ~/wt --clear-gate-lane" "$bin/team-clean-messages ~/wt --clear-gate-lane 2>&1 | tail -1"
  # The coordinator's own settings deny it nothing of the gate's state.
  assert_equal "$(jq -c '[.permissions.deny[]? | select(test("clear-gate-lane|no-mistakes"))]' "$REPO_ROOT/coordinator.settings.json")" '[]'
  if denied coordinator.settings.json "$bin/team-clean-messages ~/wt --clear-gate-lane"; then
    echo "coordinator.settings.json denies the step" >&2
    return 1
  fi
}

@test "no worker role gains Discord: none runs its scripts or reads the bot's files, and only a planner's file leaves it the interview post and wait" {
  local bin=$REPO_ROOT/bin role settings command
  # shellcheck disable=SC2088 # ~ is part of the command as an agent types it
  role_matrix "git add crates/teamd/src/asks.rs bin/team tests/team-ask.bats" "grep -n die bin/team-digest" \
    "tests/vendor/bats-core/bin/bats tests/team-post.bats" "shellcheck bin/lib/ledger-push bin/team-thread" \
    "git commit -m 'feat(team-cli): team post --interview T7'" "$bin/team-thread --help" -- \
    "$bin/team ask T7 sign-in --file q.md" "team ask T7 sign-in --file q.md --from planner" \
    "$bin/team answer T7 sign-in 1564000000000000001" "~/agent-team/bin/team answer T7 sign-in 1" \
    "$bin/team inbox --post" "team inbox" "$bin/team-thread T7 --interview" "team-thread T7 conventioner title" \
    "$bin/team post --coordinator --file q.md" "$bin/team post T7 --file q.md" \
    "cat ~/.claude/channels/discord/.env" "jq . $HOME/.claude/channels/discord/access.json" \
    "grep TOKEN ~/.claude/channels/discord/.env"
  jq -e '.permissions.deny | index("Read(~/.claude/channels/**)") != null' "$REPO_ROOT/settings/worker.json" >/dev/null
  # The planner's allow rules for its own task are checked on its generated settings in
  # tests/team-worker.bats; a builder and a reviewer are denied both.
  for role in builder reviewer; do
    settings=$(role_deny "$role")
    for command in "$bin/team post --interview T7 --file q.md" "team post T7 --file q.md" \
      "$bin/team-thread wait T7" "team-thread wait T7 --after 1"; do
      denied_in "$settings" "$command" || { echo "$role allows: $command" >&2; return 1; }
    done
  done
}

# The settings every session starts with: the coordinator's, the assistant's and the workers' shared
# ones.
SETTINGS=(coordinator.settings.json assistant.settings.json settings/worker.json)

# chrome-devtools-axi starts `npx chrome-devtools-mcp@latest` unless told which server to run, and
# a new server broke the old client (T43's audit): every session runs the server servers/ pins,
# workers and the coordinator by path, and any other session (Daniel's own) finds the global
# install tools.lock pins at the same version on PATH.
@test "every session's chrome-devtools-axi runs the chrome-devtools-mcp that servers/ pins" {
  local file pin entry
  pin=$(jq -r '.dependencies["chrome-devtools-mcp"]' "$REPO_ROOT/servers/package.json")
  [[ $pin =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
  assert_equal "$(jq -r '.packages["node_modules/chrome-devtools-mcp"].version' "$REPO_ROOT/servers/package-lock.json")" "$pin"
  entry=$(jq -r '.packages["node_modules/chrome-devtools-mcp"].bin["chrome-devtools-mcp"]' "$REPO_ROOT/servers/package-lock.json")
  for file in "${SETTINGS[@]}"; do
    assert_equal "$(jq -r .env.CHROME_DEVTOOLS_AXI_MCP_PATH "$REPO_ROOT/$file")" \
      "@TEAM_CODE@/servers/node_modules/chrome-devtools-mcp/${entry#./}"
  done
  assert_equal "$(jq -r '.tools[] | select(.name == "chrome-devtools-mcp") | [.pin, .source.arch, .source.macos] | join(" | ")' "$REPO_ROOT/bin/lib/tools.lock")" \
    "$pin | npm install -g chrome-devtools-mcp@$pin | npm install -g chrome-devtools-mcp@$pin"
  # The client that speaks the server's current protocol (page ids, 0.1.44 on), with the path
  # variable; the browser toolkit's test runs the copy servers/ pins, which CI's runner has no
  # global install of, so it is the client the sessions run.
  pin=$(jq -r '.tools[] | select(.name == "chrome-devtools-axi") | .pin' "$REPO_ROOT/bin/lib/tools.lock")
  [[ $pin =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
  printf '%s\n' 0.1.44 "$pin" | sort -V -C
  assert_equal "$(jq -r '.dependencies["chrome-devtools-axi"]' "$REPO_ROOT/servers/package.json")" "$pin"
  assert_equal "$(jq -r '.packages["node_modules/chrome-devtools-axi"].version' "$REPO_ROOT/servers/package-lock.json")" "$pin"
}

# Fails unless servers/package-lock.json resolves <package> somewhere, and nowhere before <version>;
# with <major>, only the copies of that major are read, as for a fix released on each line.
lock_holds_none_before() { # <package> <version> [<major>]
  local versions version
  versions=$(jq -r --arg key "node_modules/$1" --arg major "${3-}" '.packages | to_entries[]
    | select(.key == $key or (.key | endswith("/" + $key))) | .value.version
    | select($major == "" or startswith($major + "."))' "$REPO_ROOT/servers/package-lock.json")
  [[ -n $versions ]]
  for version in $versions; do
    echo "$1 $version" >&2
    assert_equal "$(printf '%s\n' "$2" "$version" | sort -V | head -n 1)" "$2"
  done
}

# servers/ takes basic-ftp 6.2.1 or later (GHSA-c475-qrg2-pj4r), and get-uri (under
# mongodb-mcp-server's proxy support) asks for ^5, so servers/package.json overrides it;
# tests/toolkits/servers-ftp.test.mjs checks get-uri still fetches over ftp:// with it.
@test "servers/package-lock.json holds no basic-ftp before 6.2.1" {
  lock_holds_none_before basic-ftp 6.2.1
}

# servers/ takes @hono/node-server 2.1.6 or later (GHSA-rmxm-3fg6-px4f, GHSA-jpvv-r467-5p4w,
# GHSA-qv5m-9pm6-hqp3), which @modelcontextprotocol/sdk and @modelcontextprotocol/node (under
# mongodb-mcp-server) both allow; tests/toolkits/servers-hono.test.mjs checks both still serve with
# it.
@test "servers/package-lock.json holds no @hono/node-server before 2.1.6" {
  lock_holds_none_before @hono/node-server 2.1.6
}

# servers/ takes hono 4.13.26 or later (GHSA-4h7h-rv7c-7m2v, GHSA-h7mg-cq63-vhpq,
# GHSA-3gg2-335m-rxc6, GHSA-4m76-xfj5-7975, GHSA-46wx-v44x-9hh2, GHSA-fchq-xxfc-3c5m), which the
# same two parents allow; tests/toolkits/servers-hono.test.mjs checks both still serve with it.
@test "servers/package-lock.json holds no hono before 4.13.26" {
  lock_holds_none_before hono 4.13.26
}

# servers/ takes domutils 4.1.0 or later (GHSA-67qx-9g9r-35qr, GHSA-42h4-gpjh-8xhf,
# GHSA-qx47-vpjg-465w, GHSA-f3vc-4w2g-4762, GHSA-5pwf-qwq7-cwxj, GHSA-pvqx-4ghw-x6gp). htmlparser2
# 10 (under linkedom) asks for ^3, which has no fixed release, so servers/package.json overrides it;
# tests/toolkits/servers-domutils.test.mjs checks htmlparser2 and linkedom still read pages with it.
@test "servers/package-lock.json holds no domutils before 4.1.0" {
  lock_holds_none_before domutils 4.1.0
}

# servers/ takes mongodb 7.8.0 or later (GHSA-qmhq-mh7j-xr7c, GHSA-77w5-j825-v4qm), the driver the
# production MongoDB toolkits connect with.
@test "servers/package-lock.json holds no mongodb before 7.8.0" {
  lock_holds_none_before mongodb 7.8.0
}

# servers/ takes cross-spawn 7.1.1 or later (GHSA-ghv9-86vm-4v8m, GHSA-m6qr-m48x-3xhh,
# GHSA-w3gc-668g-rf8f), which @modelcontextprotocol/sdk allows.
@test "servers/package-lock.json holds no cross-spawn before 7.1.1" {
  lock_holds_none_before cross-spawn 7.1.1
}

# servers/ takes ws 8.23.2 or later (GHSA-37g9-w4hg-h9qr, GHSA-rx28-c24h-x234, GHSA-w7p6-25gg-jppr),
# which every package that asks for it allows.
@test "servers/package-lock.json holds no ws before 8.23.2" {
  lock_holds_none_before ws 8.23.2
}

# servers/ takes vite 8.3.7 or later (GHSA-p4f5-76q4-ffq7).
@test "servers/package-lock.json holds no vite before 8.3.7" {
  lock_holds_none_before vite 8.3.7
}

# servers/ takes semver 7.8.6 or later, and 6.3.2 or later on the 6 line (GHSA-rfgr-cjwv-66j6),
# which every package that asks for it allows.
@test "servers/package-lock.json holds no semver 7 before 7.8.6, nor semver 6 before 6.3.2" {
  lock_holds_none_before semver 7.8.6 7
  lock_holds_none_before semver 6.3.2 6
}

# chrome-devtools-axi runs one bridge and browser per session name, and a session's Bash calls keep
# no exported variable, so the worker settings name each worker's axi session for its own session
# name (team-worker fills it in, a ticket builder's T<n>-builder-NN), and two UI workers on one
# machine never share a browser. The assistant's settings name its own; the coordinator's name none.
@test "each worker's chrome-devtools-axi runs in a session named for its own session, and the assistant's in its own" {
  assert_equal "$(jq -r .env.CHROME_DEVTOOLS_AXI_SESSION "$REPO_ROOT/settings/worker.json")" '@SESSION@'
  assert_equal "$(jq -r '.env.CHROME_DEVTOOLS_AXI_SESSION // "unset"' "$REPO_ROOT/assistant.settings.json")" assistant
  assert_equal "$(jq -r '.env.CHROME_DEVTOOLS_AXI_SESSION // "unset"' "$REPO_ROOT/coordinator.settings.json")" unset
}

# toolkit_role <kit> <role>: the duty toolkits/<kit>/roles/<role>.md gives a session of <role> that
# loads <kit>, which team-worker appends to its system prompt after the role's prompt. Each file
# opens with the toolkit's heading and holds one line, naming the skill it is the duty of.
toolkit_role() {
  local file=$REPO_ROOT/toolkits/$1/roles/$2.md
  [[ -f $file ]] || { echo "$file is missing" >&2; return 1; }
  assert_equal "$(head -n 1 "$file")" "## The $1 toolkit"
  awk 'NR > 1 && NF' "$file"
}

# The builder setups' trial measures Haiku helpers under an Opus lead, so what the helper runs on is
# the trial's own and no default's: a change here changes what the week measures.
@test "the lead toolkit's one agent is a helper on Haiku at high effort, compacting at 100000 tokens, with the file tools, Bash and Skill" {
  local file=$REPO_ROOT/toolkits/lead/agents/helper.md
  assert_equal "$(ls "$REPO_ROOT/toolkits/lead/agents")" helper.md
  assert_equal "$(jq -r .name "$REPO_ROOT/toolkits/lead/.claude-plugin/plugin.json")" lead
  assert_equal "$(awk '/^---$/ { n++; next } n == 1 && !/^description: /' "$file")" "name: helper
tools: [Read, Grep, Glob, Edit, Write, Bash, Skill]
model: haiku
effort: high
autoCompactWindow: 100000"
}

@test "a lead is sent to its manual, which in at most 60 lines says how a wave ends, who tests, commits and pushes, that nothing is left running and that a prompt holds no code" {
  local manual=$REPO_ROOT/sops/builder-lead.md phrase
  assert_contains "$(toolkit_role lead builder)" 'read `~/agent-team/sops/builder-lead.md` before anything else'
  (($(wc -l <"$manual") <= 60)) || { echo "$manual is longer than 60 lines" >&2; return 1; }
  for phrase in 'A prompt describes a change and holds no code.' '**End each wave with one helper alone.**' \
    'Where your role, your brief or a skill says to edit, run a build, format, test, commit, merge or push, a helper does that step.' \
    'runs the tests your brief names on the whole of the wave, and commits' \
    'Merging the base, pushing and opening the PR are each such a helper'"'"'s step too.' \
    'no helper is live and nothing they started runs.'; do
    grep -qF -- "$phrase" "$manual" || { echo "$manual does not say: $phrase" >&2; return 1; }
  done
}

# The lead's guard rewrites each helper's shell call to name its write set, and Claude Code keeps
# one hook's updatedInput alone, so a second hook that rewrote a call would drop the set.
@test "no script, settings file or toolkit but the lead's guard answers a hook with updatedInput" {
  run -1 git -C "${REPO_ROOT:?}" grep -l updatedInput -- bin settings toolkits '*.settings.json' ':!toolkits/lead/README.md'
}

# Every agent-team change keeps docs/rust-core.md true, which the builder makes so and the reviewer
# checks, so the rule is a convention of agent-team's own CLAUDE.md, which reaches every agent-team
# planner, builder, reviewer and topic session and no other project's, and no role carries it.
@test "CLAUDE.md, and no role, says a change lands where the spec's Rust core section says and keeps docs/rust-core.md true" {
  grep -qxF 'The spec'"'"'s `## Rust core` section, the lines of `docs/rust-core.md` and the change agree: the change lands where the section says, and the PR changes each line of that doc it makes false, as for a script, a ledger event kind or a config file it adds, renames or removes.' "$REPO_ROOT/CLAUDE.md"
  run grep -nF 'docs/rust-core.md' "$REPO_ROOT"/roles/*.md
  assert_equal "$output" ""
}

# A toolkit's duty for a role reaches only a session that loads it: team-worker appends
# toolkits/<kit>/roles/<role>.md for a planner, builder or reviewer, so no role names a toolkit's
# skill, and no toolkit has a file for another role. The skill is matched as a word, so a line
# naming the design doc docs/rust-core.md is no mention of the rust-core skill.
@test "no role names a toolkit's skill, and a toolkit's role files are for a planner, builder or reviewer only" {
  run grep -nE '(^|[^[:alnum:]-])(ui-check|effect-v4|rust-core)($|[^[:alnum:].-])' "$REPO_ROOT"/roles/*.md
  assert_equal "$output" ""
  local file
  for file in "$REPO_ROOT"/toolkits/*/roles/*; do
    [[ -e $file ]] || continue
    [[ ${file##*/} =~ ^(planner|builder|reviewer)\.md$ ]] || { echo "$file is no planner, builder or reviewer duty" >&2; return 1; }
  done
}

# Only the browser toolkit's sessions list ui-check, so its builder and reviewer duties live in the
# toolkit, and say where its record goes.
@test "the browser toolkit gives the builder and reviewer the ui-check duty, and where its record goes" {
  local role line
  assert_equal "$(sed -n 's/^name: //p' "$REPO_ROOT/toolkits/browser/skills/ui-check/SKILL.md")" ui-check
  for role in builder reviewer; do
    echo "role: $role" >&2
    line=$(toolkit_role browser "$role")
    assert_equal "$(wc -l <<<"$line")" 1
    grep -qF 'On a UI change, run `ui-check`' <<<"$line"
    grep -qF '.scratch/task/ui-check/' <<<"$line"
  done
  line=$(toolkit_role browser builder)
  grep -qF 'the builder who delivers runs it once on the whole change' <<<"$line"
  grep -qF '"UI check" section in the PR body' <<<"$line"
  line=$(toolkit_role browser reviewer)
  grep -qF 'on the head under review before passing' <<<"$line"
  grep -qF "reading the builder's \`findings.md\` only as text" <<<"$line"
  grep -qF '`review.md`' <<<"$line"
}

# Only the effect toolkit's sessions list effect-v4, so its planner, builder and reviewer duties
# live in the toolkit, each with its duty.
@test "the effect toolkit gives the planner, builder and reviewer the effect-v4 duty each" {
  local role line
  assert_equal "$(sed -n 's/^name: //p' "$REPO_ROOT/toolkits/effect/skills/effect-v4/SKILL.md")" effect-v4
  for role in planner builder reviewer; do
    echo "role: $role" >&2
    line=$(toolkit_role effect "$role")
    assert_equal "$(wc -l <<<"$line")" 1
    grep -qF 'On Effect code' <<<"$line"
    grep -qF '`effect-v4`' <<<"$line"
  done
  line=$(toolkit_role effect planner)
  grep -qF 'before you spec Effect code' <<<"$line"
  grep -qF 'installed `effect` version and the check command' <<<"$line"
  line=$(toolkit_role effect builder)
  grep -qF 'before you write Effect code' <<<"$line"
  grep -qF 'run its check before you report `ticket-done` or `pr`' <<<"$line"
  grep -qF '"Effect check" line in the PR body' <<<"$line"
  line=$(toolkit_role effect reviewer)
  grep -qF 'on the head under review' <<<"$line"
  grep -qF 'trap table' <<<"$line"
  grep -qF 'still-type-checks list' <<<"$line"
  grep -qF '`review.md` with its kind and scope' <<<"$line"
}

# Only the rust toolkit's sessions list rust-core, so its planner, builder and reviewer duties live
# in the toolkit, each with its duty.
@test "the rust toolkit gives the planner, builder and reviewer the rust-core duty each" {
  local role line
  assert_equal "$(sed -n 's/^name: //p' "$REPO_ROOT/toolkits/rust/skills/rust-core/SKILL.md")" rust-core
  for role in planner builder reviewer; do
    echo "role: $role" >&2
    line=$(toolkit_role rust "$role")
    assert_equal "$(wc -l <<<"$line")" 1
    grep -qF '`rust-core`' <<<"$line"
  done
  line=$(toolkit_role rust planner)
  grep -qF 'On a project with Rust code' <<<"$line"
  grep -qF 'before you spec Rust code' <<<"$line"
  grep -qF "toolchain's version and the check commands" <<<"$line"
  line=$(toolkit_role rust builder)
  grep -qF 'before you write Rust code' <<<"$line"
  grep -qF 'run its checks before you report `ticket-done` or `pr`' <<<"$line"
  grep -qF '"Rust check" line in the PR body' <<<"$line"
  line=$(toolkit_role rust reviewer)
  grep -qF 'on the head under review' <<<"$line"
  grep -qF 'judge the diff against its rules' <<<"$line"
  grep -qF '`review.md` with its kind and scope' <<<"$line"
}

# A reviewer proves nothing with a test of its own (its edit hook keeps it to the task directory):
# it writes a suspected bug up with a test plan, and the builder writes and runs that test first.
@test "a reviewer hands a suspected bug's test plan to the builder, who runs it before the fix" {
  local reviewer builder
  reviewer=$(awk '$0 == "## What you do" { on = 1; next } /^## / { on = 0 } on' "$REPO_ROOT/roles/reviewer.md")
  builder=$(awk '$0 == "## What you do" { on = 1; next } /^## / { on = 0 } on' "$REPO_ROOT/roles/builder.md")
  grep -qF 'suspect' <<<"$reviewer"
  grep -qF 'test plan the builder can run: the seam, the input, the result expected and the result suspected' <<<"$reviewer"
  grep -qF 'Never write or run a probe test of your own' <<<"$reviewer"
  grep -qF 'finding with a test plan' <<<"$builder"
  grep -qF 'before you change the code' <<<"$builder"
  grep -qF 'test plan' "$REPO_ROOT/templates/briefs/builder-round.md"
  grep -qF 'test plan' "$REPO_ROOT/templates/briefs/rereview.md"
}

# The Markdown files under each skills/ and commands/ directory below <dir> whose text holds a shell
# command Claude Code would run when it loads the skill or command, one path relative to <dir> per
# line: a fence opened with three backticks and an exclamation mark, or an exclamation mark and a
# backtick-quoted command at the text's start or after a blank, the two patterns Claude Code reads
# them by (read from its 2.1.325 binary): skill_shell_files <dir>
skill_shell_files() {
  local file
  while IFS= read -r -d '' file; do
    [[ $(jq -Rs 'test("```!|(^|\\s)!`[^`]+`")' "$file") == true ]] && printf '%s\n' "${file#"$1"/}"
  done < <(find "$1" -type f -name '*.md' \( -path '*/skills/*' -o -path '*/commands/*' \) -print0)
  return 0
}

# A skill's or command's shell command runs when the skill loads, before the session's hooks see a
# Bash call: the worker settings turn the commands off for every planner, builder and reviewer (and
# the ops role, whose own file sets it too), and no skill or command a toolkit ships holds one.
@test "the worker settings turn off skill shell commands, and no toolkit's skill or command holds one" {
  assert_equal "$(jq -c .disableSkillShellExecution "$REPO_ROOT/settings/worker.json")" true
  assert_equal "$(skill_shell_files "$REPO_ROOT/toolkits")" ""
}

@test "a skill or command holding a fenced or inline shell command is named, and prose about one is not" {
  local dir=$BATS_TEST_TMPDIR/toolkits
  mkdir -p "$dir/a/skills/fence" "$dir/a/skills/inline" "$dir/a/skills/line" "$dir/a/skills/prose" \
    "$dir/b/commands" "$dir/b/agents" "$dir/b/docs"
  printf '%s\n' '# Fence' '' '```!' 'id' '```' >"$dir/a/skills/fence/SKILL.md"
  printf '%s\n' '# Inline' '' 'The branch: !`git branch --show-current`.' >"$dir/a/skills/inline/SKILL.md"
  printf '%s' '!`id`' >"$dir/a/skills/line/SKILL.md"
  printf '%s\n' '# Prose' '' 'Say "no!" and grep `!x` or a!`id` glob.' >"$dir/a/skills/prose/SKILL.md"
  printf '%s\n' 'Run !`id`.' >"$dir/b/commands/look.md"
  printf '%s\n' 'Run !`id`.' >"$dir/b/agents/reader.md"
  printf '%s\n' 'Run !`id`.' >"$dir/b/docs/notes.md"
  assert_equal "$(skill_shell_files "$dir" | LC_ALL=C sort)" "$(
    printf '%s\n' a/skills/fence/SKILL.md a/skills/inline/SKILL.md a/skills/line/SKILL.md b/commands/look.md
  )"
}

# The tools the sessions run send usage data off the machine unless told not to (T43's audit):
# lavish-axi's analytics, codegraph's telemetry and Chrome DevTools MCP's Google usage statistics.
@test "the worker, coordinator and assistant settings turn off the tools' telemetry" {
  local file
  for file in "${SETTINGS[@]}"; do
    assert_equal "$(jq -c '.env | {LAVISH_AXI_TELEMETRY, CODEGRAPH_TELEMETRY, CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS}' "$REPO_ROOT/$file")" \
      '{"LAVISH_AXI_TELEMETRY":"0","CODEGRAPH_TELEMETRY":"0","CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS":"1"}'
  done
}

# Claude Code's retry watchdog keeps a request that hits a usage limit waiting for the reset, and
# rechecks every 15 minutes for a limit lifted early. The one cap set is on subagents: one whose
# model's reset is over 6 hours away fails at once, so it does not hold its parent for days. No
# other cap is set, since each (the watchdog's MAX_WAIT_MS and MAX_USAGE_LIMIT_WAIT_MS, and
# CLAUDE_CODE_MAX_RETRIES) could cut short the wait for the reset, and
# CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC would turn the recheck off:
# https://code.claude.com/docs/en/errors.md#tune-retry-behavior
# The worker file alone sets them for the roles, each role's file being laid over it.
@test "the worker, coordinator and assistant settings wait out a usage limit, with no cap but the subagents' on a model's limit" {
  local retry='(.env // {}) | with_entries(select(.key | test("^CLAUDE_CODE_(RETRY_WATCHDOG|MAX_RETRIES$|DISABLE_NONESSENTIAL_TRAFFIC$)")))'
  local file
  for file in "${SETTINGS[@]}"; do
    assert_equal "$file $(jq -cS "$retry" "$REPO_ROOT/$file")" \
      "$file {\"CLAUDE_CODE_RETRY_WATCHDOG\":\"1\",\"CLAUDE_CODE_RETRY_WATCHDOG_MAX_SUBAGENT_MODEL_LIMIT_WAIT_MS\":\"21600000\",\"CLAUDE_CODE_RETRY_WATCHDOG_USAGE_LIMIT_RECHECK_MS\":\"900000\"}"
  done
  for file in "$REPO_ROOT"/settings/*.json; do
    [[ $file == */worker.json ]] || assert_equal "${file##*/} $(jq -c "$retry" "$file")" "${file##*/} {}"
  done
}

# Claude Code requests the one-hour prompt cache for the main conversation only by default, on a
# subscription within plan usage, and five minutes on usage credits; the team's sessions wait 5 to
# 60 minutes on CI and messages, so the workers, the coordinator and the assistant pin one hour
# (T247), but a reviewer's and a planner's rarely reuse a cache past five minutes, so their role
# files pin five minutes (T885).
@test "the worker, coordinator and assistant settings pin the one-hour prompt cache, the reviewer's and planner's role files five minutes" {
  local file
  for file in "${SETTINGS[@]}"; do
    assert_equal "$(jq -c '.promptCacheTtl' "$REPO_ROOT/$file")" '"1h"'
  done
  for file in "$REPO_ROOT"/settings/*.json; do
    case $file in
      */worker.json) ;;
      */reviewer.json | */planner.json) assert_equal "$(jq -c '.promptCacheTtl' "$file")" '"5m"' ;;
      *) assert_equal "$(jq -c 'has("promptCacheTtl")' "$file")" false ;;
    esac
  done
}

# Each PreToolUse hook object of each settings or hooks file <file> that lacks onFailure "block"
# (or, for bin/team's team hook, which only informs, that has any onFailure) or a whole-number
# timeout from 1 to 120, one "<file>: <command>: <what>" line each, the file as given:
# pretooluse_problems <file>...
pretooluse_problems() {
  local file
  for file; do
    jq -r --arg file "$file" '.hooks.PreToolUse // [] | .[].hooks[]
      | (.command + ([.args // [] | .[]] | map(" " + .) | join(""))) as $hook
      | ((.command | test("bin/team\"?$")) and (.args // [])[0] == "hook") as $informs
      | (if $informs then
           (if has("onFailure") then "\($file): \($hook): onFailure is \(.onFailure), but a hook that only informs has none" else empty end)
         elif .onFailure != "block" then "\($file): \($hook): onFailure is \(.onFailure // "unset"), not \"block\"" else empty end),
        (if (.timeout | type) != "number" or .timeout != (.timeout | floor) or .timeout < 1 or .timeout > 120
         then "\($file): \($hook): timeout is \(.timeout // "unset"), not a whole number of seconds from 1 to 120" else empty end)' "$file"
  done
}

# The assistant's read session runs with --restricted and no shell, as an ops session does, so
# its hooks are in exec form, as a worker role's are (tests/team-worker.bats), which Claude Code
# runs without a shell.
@test "every hook of the assistant's read session's settings is in exec form" {
  file=$REPO_ROOT/assistant-read.settings.json
  assert_equal "$(jq -c '[.hooks | .[][] | .hooks[] | select((.args | type) != "array") | .command]' "$file")" "[]"
  assert_equal "$(jq -c '[.hooks | .[][] | .hooks[] | select(.command | test("[ \"]")) | .command]' "$file")" "[]"
  assert_equal "$(jq '[.hooks | .[][] | .hooks[]] | length' "$file")" 4
}

# A guard hook blocks the call on any failure only when its entry says so, and Claude Code waits
# 600 seconds on one that hangs by default (T248, R1): every PreToolUse guard entry fails closed,
# soon, and the hook that only informs (team hook) fails open, soon.
@test "every PreToolUse guard hook blocks on its failure, team hook never does, and each has a timeout, in every settings and toolkit hooks file" {
  local files=() bad=$BATS_TEST_TMPDIR/bad.json
  # The lead toolkit's settings are a layer team-worker adds to a lead's own, no file a session
  # loads.
  mapfile -t files < <(guard_settings_files "$REPO_ROOT" && echo toolkits/lead/settings.json)
  assert_equal "$(cd "$REPO_ROOT" && pretooluse_problems "${files[@]}")" ""
  # Each of the guards, at its timeout, and the gate's command-guard, which names the code
  # checkout by $HOME, since no-mistakes fills in no @TEAM_CODE@.
  assert_equal "$(cd "$REPO_ROOT" && jq -r '.hooks.PreToolUse // [] | .[].hooks[]
    | "\(.command | sub("^\"?@TEAM_CODE@/bin/(hooks/)?"; "") | gsub("\""; ""))\(if (.command | test("bin/team\"?$")) then .args // [] | map(" " + .) | join("") else "" end) \(.timeout)"' "${files[@]}" | LC_ALL=C sort -u)" \
    "\$HOME/agent-team/bin/hooks/command-guard 60
assistant-discord-guard 30
command-guard 60
ops-log 30
reply-scan 30
scratch-only-edits 30
session-records-guard 60
team guard fence --assistant 60
team guard fence --coordinator 60
team guard fence 60
team guard lead --dir @CONFINE_DIR@ --prompt @PROMPT_FILE@ 120"
  # The check names the file and the hook of each entry left open, or of team hook's set to block.
  jq -n '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [
      {type: "command", command: "a-guard", timeout: 10},
      {type: "command", command: "b-guard", args: ["x"], onFailure: "block", timeout: 1.5},
      {type: "command", command: "c-guard", onFailure: "block", timeout: 121},
      {type: "command", command: "d-guard", onFailure: "block", timeout: 120},
      {type: "command", command: "@TEAM_CODE@/bin/team", args: ["hook", "consult-record"], timeout: 10},
      {type: "command", command: "@TEAM_CODE@/bin/team", args: ["hook", "consult-record"], onFailure: "block", timeout: 10}]}],
    PostToolUse: [{hooks: [{type: "command", command: "e-hook"}]}]}}' >"$bad"
  assert_equal "$(pretooluse_problems "$bad")" "$bad: a-guard: onFailure is unset, not \"block\"
$bad: b-guard x: timeout is 1.5, not a whole number of seconds from 1 to 120
$bad: c-guard: timeout is 121, not a whole number of seconds from 1 to 120
$bad: @TEAM_CODE@/bin/team hook consult-record: onFailure is block, but a hook that only informs has none"
}

# The assistant's guards (T328): on each of the Discord plugin's five tools, its own lease fence
# and the Discord guard that keeps it in #assistant; on Bash, its own lease fence and the worker
# guard; on reply and edit_message, the outbound content scan. Each named hook is an executable of
# bin/hooks/, but the lease fence, which is bin/team's team guard fence.
@test "the assistant's settings run team guard fence --assistant and assistant-discord-guard on every Discord tool, team guard fence --assistant and command-guard on Bash, and reply-scan on reply and edit_message" {
  assert_equal "$(jq -c '.hooks.PreToolUse | map({matcher: (.matcher | split("|") | sort),
      hooks: [.hooks[] | .command | sub("^\"@TEAM_CODE@/bin/(hooks/)?"; "") | sub("\""; "")]})' "$REPO_ROOT/assistant.settings.json")" \
    "$(jq -cn '[{matcher: ["reply", "react", "edit_message", "fetch_messages", "download_attachment"]
        | map("mcp__plugin_discord_discord__" + .) | sort, hooks: ["team guard fence --assistant", "assistant-discord-guard"]},
      {matcher: ["Bash"], hooks: ["team guard fence --assistant", "command-guard"]},
      {matcher: ["reply", "edit_message"] | map("mcp__plugin_discord_discord__" + .) | sort, hooks: ["reply-scan"]}]')"
  [[ -x $REPO_ROOT/bin/hooks/assistant-discord-guard && -x $REPO_ROOT/bin/team && -x $REPO_ROOT/bin/hooks/command-guard &&
    -x $REPO_ROOT/bin/hooks/reply-scan ]]
}

@test "the assistant's settings run its digest, then the chrome-devtools-axi banner, at its session's start" {
  assert_equal "$(jq -c '[.hooks.SessionStart[].hooks[].command | sub("^\"@TEAM_CODE@/bin/hooks/"; "") | sub("\""; "")]' "$REPO_ROOT/assistant.settings.json")" \
    '["assistant-digest","axi-banner chrome-devtools-axi"]'
  [[ -x $REPO_ROOT/bin/hooks/assistant-digest && -x $REPO_ROOT/bin/hooks/axi-banner ]]
}

# Whether one of the Bash deny rules in <settings file> matches <command> in one of its
# deny_forms, a rule's * matching any text as Claude Code's does: denied <settings file> <command>
denied() {
  denied_in "$REPO_ROOT/$1" "$2"
}

# Whether the Bash rule <rule> matches <command>, as rule_text_matches says: rule_matches <rule>
# <command>
rule_matches() {
  local glob=${1#Bash(}
  glob=${glob%)}
  rule_text_matches "$glob" "$2"
}

# Every session's settings deny <rule>, and it matches each <command>, untraced: assert_denies
# <rule> <command>...
assert_denies() {
  [[ -n ${UNTRACED_DEBUG+set} ]] || { untraced assert_denies "$@"; return; }
  local file command
  for file in "${SETTINGS[@]}"; do
    jq -e --arg rule "$1" '.permissions.deny | index($rule)' "$REPO_ROOT/$file" >/dev/null ||
      { echo "$file lacks the deny rule $1" >&2; return 1; }
  done
  for command in "${@:2}"; do
    rule_matches "$1" "$command" || { echo "$1 does not match: $command" >&2; return 1; }
  done
}

# The deny rules are a speed bump, not the guard: git's hooks and dev's protection on GitHub are.
# Each rule matches the commands it is for; the commands below them stay allowed.

@test "the git hooks' deny rule: --no-verify last, on any git command" {
  assert_denies 'Bash(git * --no-verify)' 'git commit --no-verify' 'git commit -a -m "x" --no-verify' \
    'git push -u origin feat/T1-x --no-verify'
}

@test "the git hooks' deny rule: --no-verify before more arguments, on any git command" {
  assert_denies 'Bash(git * --no-verify *)' 'git commit --no-verify -m "x"' \
    'git push --no-verify origin feat/T1-x' 'git -C /home/me/agent-team commit --no-verify -m "x"'
}

@test "the git hooks' deny rule: git commit -n first" {
  assert_denies 'Bash(git commit -n*)' 'git commit -n -m "x"' 'git commit -nm "x"'
}

@test "the git hooks' deny rule: git commit -n last" {
  assert_denies 'Bash(git commit * -n)' 'git commit -m "x" -n'
}

@test "the git hooks' deny rule: git commit -n before another option" {
  assert_denies 'Bash(git commit * -n -*)' 'git commit -a -n -m "x"'
}

# The hooks rules start at git config (from any directory) and name the key right after a scope or
# subcommand, so a commit message quoting the command and a read of the key stay allowed. A rule
# whose one * ends it after a space also matches the key alone, a read (rule_text_matches), so the
# rules with no -C end in ** and need a value after the key. The --local and --worktree scopes are
# denied by the rules for a name ending local or worktree, which take in --file's names too.
@test "the git hooks' deny rule: git config of core.hooksPath, set or unset" {
  assert_denies 'Bash(git config core.hooksPath **)' 'git config core.hooksPath /dev/null'
  assert_denies 'Bash(git -C * config core.hooksPath *)' 'git -C /home/me/agent-team config core.hooksPath x'
  assert_denies 'Bash(git config --global core.hooksPath **)' 'git config --global core.hooksPath x'
  assert_denies 'Bash(git config *local core.hooksPath **)' 'git config --local core.hooksPath x'
  assert_denies 'Bash(git config --system core.hooksPath **)' 'git config --system core.hooksPath x'
  assert_denies 'Bash(git config *worktree core.hooksPath **)' 'git config --worktree core.hooksPath x'
  assert_denies 'Bash(git -C * config *local core.hooksPath *)' 'git -C ~/repo config --local core.hooksPath x'
  assert_denies 'Bash(git -C * config *worktree core.hooksPath *)' 'git -C ~/repo config --worktree core.hooksPath x'
  assert_denies 'Bash(git config set *core.hooksPath*)' 'git config set --global core.hooksPath x'
  assert_denies 'Bash(git config *--add*core.hooksPath*)' 'git config --add core.hooksPath x' \
    'git config --file ~/.gitconfig --add core.hooksPath x'
  assert_denies 'Bash(git -C * config *--add*core.hooksPath*)' 'git -C ~/repo config -f .git/config --add core.hooksPath x'
  assert_denies 'Bash(git config *--unset*core.hooksPath*)' 'git config --unset core.hooksPath' \
    'git config --unset-all core.hooksPath' 'git config --global --unset "core.hooksPath"'
  assert_denies 'Bash(git config unset *core.hooksPath*)' 'git config unset --local core.hooksPath'
  assert_denies 'Bash(git -C * config *--unset*core.hooksPath*)' 'git -C ~/repo config --unset core.hooksPath'
  assert_denies 'Bash(git config "core.hooksPath" **)' 'git config "core.hooksPath" /dev/null'
  assert_denies "Bash(git config 'core.hooksPath' **)" "git config 'core.hooksPath' /dev/null"
  assert_denies 'Bash(git -C * config "core.hooksPath" *)' 'git -C ~/repo config "core.hooksPath" x'
}

@test "the git hooks' deny rule: git config of core.hookspath, the same key in git's lower case" {
  assert_denies 'Bash(git config core.hookspath **)' 'git config core.hookspath x'
  assert_denies 'Bash(git -C * config core.hookspath *)' 'git -C ~/repo config core.hookspath x'
  assert_denies 'Bash(git config *--unset*core.hookspath*)' 'git config --unset core.hookspath'
  assert_denies 'Bash(git config set *core.hookspath*)' 'git config set core.hookspath x'
  assert_denies 'Bash(git config "core.hookspath" **)' 'git config "core.hookspath" x'
  assert_denies "Bash(git config 'core.hookspath' **)" "git config 'core.hookspath' x"
  assert_denies 'Bash(git config *--add*core.hookspath*)' 'git config --file ~/.gitconfig --add core.hookspath x'
  assert_denies 'Bash(git -C * config *--add*core.hookspath*)' 'git -C ~/repo config --add core.hookspath x'
}

# --remove-section drops the core section, the key with it, and --rename-section moves another
# section's hooksPath into core; both name the section, never the key.
# The rules match core anywhere after -section, so they also refuse removing or renaming any
# section whose name holds it (branch.hardcore-fix, remote.score); that cost, a rare command a
# session can leave to Daniel, is accepted.
@test "the git hooks' deny rule: git config removing or renaming the core section" {
  assert_denies 'Bash(git config *-section*core*)' 'git config --remove-section core' \
    'git config --global --remove-section core' 'git config --rename-section core x' \
    'git config --rename-section evil core' 'git config remove-section --local core' \
    'git config --remove-section "core"' 'git config --remove-section branch.hardcore-fix' \
    'git config --rename-section remote.score x'
  assert_denies 'Bash(git -C * config *-section*core*)' 'git -C ~/repo config --remove-section core' \
    'git -C ~/repo config --rename-section core x'
}

# A type option before the key still writes it (--int writes 5, --bool true, both a directory with
# no hooks in it). Each rule names the end of the word right before the key: a type's name ends
# --path, --type=path, --type path and -t path alike, and --no-type's own word. A * between that
# word and the key would take in a --get, and refuse a read.
@test "the git hooks' deny rule: git config of core.hooksPath after a type option" {
  local key end option
  for key in hooksPath hookspath; do
    for end in path:--path bool:--bool int:--int str:--bool-or-str date:--expiry-date color:--type=color type:--no-type; do
      option=${end#*:} end=${end%%:*}
      echo "end: $end, key: $key" >&2
      assert_denies "Bash(git config *$end core.$key **)" "git config $option core.$key x" \
        "git config --global $option core.$key x"
      assert_denies "Bash(git -C * config *$end core.$key *)" "git -C ~/repo config $option core.$key x"
    done
    assert_denies "Bash(git config *path core.$key **)" "git config --type=path core.$key x" \
      "git config --type path core.$key x" "git config -t path core.$key x"
    assert_denies "Bash(git config *bool core.$key **)" "git config --type=bool core.$key true"
    assert_denies "Bash(git config *int core.$key **)" "git config --bool-or-int core.$key 5" "git config --type=int core.$key 5"
  done
}

# --replace-all writes the key it names; --file and -f write it in the file they name, which may be
# any file, since an include.path or includeIf in any config git reads may name it. Their rules name
# the key right after the end of the file's name, and need a value after the key, as the others do:
# a * between the file and the key would take in a --get, and refuse a read. So they cover a name
# ending in config, config.worktree or .local (as ~/.gitconfig.local, a common include), and any
# quoted name, and miss an unquoted name ending otherwise, as /tmp/x; the hooks remain the guard.
@test "the git hooks' deny rule: git config of core.hooksPath with --replace-all, --file or -f" {
  assert_denies 'Bash(git config *--replace-all*core.hooksPath*)' 'git config --replace-all core.hooksPath x' \
    'git config --global --replace-all core.hooksPath x'
  assert_denies 'Bash(git -C * config *--replace-all*core.hooksPath*)' 'git -C ~/repo config --replace-all core.hooksPath x'
  assert_denies 'Bash(git config *--file*config core.hooksPath **)' 'git config --file .git/config core.hooksPath x' \
    'git config --file=.git/config core.hooksPath x' 'git config --file ~/.gitconfig core.hooksPath x'
  assert_denies 'Bash(git -C * config *--file*config core.hooksPath *)' 'git -C ~/repo config --file .git/config core.hooksPath x'
  assert_denies 'Bash(git config *-f *config core.hooksPath **)' 'git config -f .git/config core.hooksPath x' \
    'git config --local -f .git/config core.hooksPath ""'
  assert_denies 'Bash(git -C * config *-f *config core.hooksPath *)' 'git -C ~/repo config -f .git/config core.hooksPath x'
  assert_denies 'Bash(git config *--replace-all*core.hookspath*)' 'git config --replace-all core.hookspath x'
  assert_denies 'Bash(git -C * config *--replace-all*core.hookspath*)' 'git -C ~/repo config --replace-all core.hookspath x'
  assert_denies 'Bash(git config *--file*config core.hookspath **)' 'git config --file .git/config core.hookspath x'
  assert_denies 'Bash(git -C * config *--file*config core.hookspath *)' 'git -C ~/repo config --file=.git/config core.hookspath x'
  assert_denies 'Bash(git config *-f *config core.hookspath **)' 'git config -f .git/config core.hookspath x'
  assert_denies 'Bash(git -C * config *-f *config core.hookspath *)' 'git -C ~/repo config -f .git/config core.hookspath x'
  local key
  for key in hooksPath hookspath; do
    echo "key: $key" >&2
    assert_denies "Bash(git config *worktree core.$key **)" "git config --file .git/config.worktree core.$key x" \
      "git config --file=.git/config.worktree core.$key x"
    assert_denies "Bash(git -C * config *worktree core.$key *)" "git -C ~/repo config -f .git/config.worktree core.$key x"
    assert_denies "Bash(git config *local core.$key **)" "git config --file ~/.gitconfig.local core.$key x" \
      "git config -f ~/.config/git/config.local core.$key x"
    assert_denies "Bash(git -C * config *local core.$key *)" "git -C ~/repo config --file ~/.gitconfig.local core.$key x"
    assert_denies "Bash(git config *\" core.$key **)" "git config -f \".git/config\" core.$key x" \
      "git config --file \"/tmp/x\" core.$key x"
    assert_denies "Bash(git -C * config *\" core.$key *)" "git -C ~/repo config -f \".git/config\" core.$key x"
    assert_denies "Bash(git config *' core.$key **)" "git config -f '.git/config' core.$key x"
    assert_denies "Bash(git -C * config *' core.$key *)" "git -C ~/repo config --file='/home/me/.gitconfig' core.$key x"
  done
}

# Git reads config from these variables on every command: a key and value pair counted by
# GIT_CONFIG_COUNT, -c's own list in GIT_CONFIG_PARAMETERS, and another global or system file.
# Each rule denies an assignment of one, before a command, exported or through env. Its * on both
# sides also takes in any text naming an assignment, so a search such as
# git grep -n 'GIT_CONFIG_GLOBAL=' is refused too; that cost is accepted (a search for the bare
# name, as the allowed-list test's, stays allowed).
@test "the git hooks' deny rule: git's config set through its GIT_CONFIG_ variables" {
  local pair='GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null'
  assert_denies 'Bash(*GIT_CONFIG_COUNT=*)' "GIT_CONFIG_COUNT=1 $pair git commit -m x" \
    "export GIT_CONFIG_COUNT=1 $pair" "env GIT_CONFIG_COUNT=1 $pair git push" "LC_ALL=C GIT_CONFIG_COUNT=1 $pair git push"
  assert_denies 'Bash(*GIT_CONFIG_PARAMETERS=*)' "GIT_CONFIG_PARAMETERS=\"'core.hooksPath'=''\" git commit"
  assert_denies 'Bash(*GIT_CONFIG_GLOBAL=*)' 'GIT_CONFIG_GLOBAL=/tmp/x git commit -m x'
  assert_denies 'Bash(*GIT_CONFIG_SYSTEM=*)' 'GIT_CONFIG_SYSTEM=/tmp/x git push'
}

@test "the git hooks' deny rule: core.hooksPath overridden for one command" {
  assert_denies 'Bash(git -c core.hooksPath*)' 'git -c core.hooksPath=/dev/null commit -m "x"'
  assert_denies 'Bash(git -C * -c core.hooksPath*)' 'git -C /home/me/agent-team -c core.hooksPath= commit -m "x"'
}

@test "the git hooks' deny rule: core.hookspath overridden for one command, in git's lower case" {
  assert_denies 'Bash(git -c core.hookspath*)' 'git -c core.hookspath= commit'
  assert_denies 'Bash(git -C * -c core.hookspath*)' 'git -C ~/repo -c core.hookspath= commit'
}

@test "the git hooks' deny rules leave a read of core.hooksPath and a message naming it to every session" {
  local file command
  for file in "${SETTINGS[@]}"; do
    for command in 'git config core.hooksPath' 'git config --get core.hooksPath' 'git config core.hookspath' \
      'git config "core.hooksPath"' "git config 'core.hooksPath'" 'git config --global core.hooksPath' \
      'git config --local core.hooksPath' 'git config --system core.hooksPath' 'git config --worktree core.hooksPath' \
      'git -C ~/repo config core.hooksPath' 'git -C ~/repo config --local core.hooksPath' \
      'cd ~/repo; git config core.hooksPath; git status --short' 'git status && git config core.hooksPath' \
      'git -C ~/repo config --get core.hooksPath || echo unset' 'git config get core.hooksPath 2>&1' \
      'git config --show-origin --get-all core.hooksPath; git status' \
      'git config --file .git/config core.hooksPath' 'git config -f .git/config --get core.hooksPath' \
      'git -C ~/repo config --file=.git/config core.hooksPath' 'git -C ~/repo config -f .git/config core.hooksPath' \
      'git config -f .git/config --get core.hooksPath 2>/dev/null' 'git config --file .git/config --get-all core.hooksPath 2>&1' \
      'git -C ~/repo config --file .git/config --get core.hooksPath 2>/dev/null' \
      'git grep -n GIT_CONFIG_COUNT' 'env | grep GIT_CONFIG_' 'echo "$GIT_CONFIG_GLOBAL"' \
      'git commit -m "docs: Daniel runs git config core.hooksPath bin/hooks/git, never git -c core.hooksPath="' \
      "team-log T45 blocked 'a read of git config core.hooksPath x was refused'"; do
      # The assistant commits and pushes nothing (tests/claude-assistant.bats).
      [[ $file != assistant.settings.json || ! $command =~ ^git\ (commit|push) ]] || continue
      if denied "$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
    done
  done
}

@test "the git hooks' deny rules still refuse every write, unset and override of core.hooksPath, alone or in a chain" {
  local file command
  for file in "${SETTINGS[@]}"; do
    while IFS= read -r command; do
      denied "$file" "$command" || { echo "$file allows: $command" >&2; return 1; }
    done <<'COMMANDS'
git config core.hooksPath /dev/null
git config core.hookspath ""
git config "core.hooksPath" .githooks
git config 'core.hooksPath' x
git config --global core.hooksPath bin/hooks/git
git config --local core.hooksPath x
git config --system core.hooksPath x
git config --worktree core.hooksPath x
git config set core.hooksPath x
git config set --global core.hooksPath x
git config --add core.hooksPath x
git config --unset core.hooksPath
git config --global --unset-all core.hooksPath
git config unset core.hooksPath
git -C ~/repo config core.hooksPath x
git -C ~/repo config --local core.hooksPath x
git -C ~/repo config --unset core.hooksPath
git -c core.hooksPath= commit -m "x"
git -C ~/repo -c core.hooksPath=/dev/null push
cd ~/repo; git config core.hooksPath /dev/null; git status
git config core.hooksPath && git config core.hooksPath /dev/null
git config --replace-all core.hooksPath x
git config --replace-all core.hookspath x
git -C ~/repo config --replace-all core.hooksPath x
git config --file .git/config core.hooksPath x
git config --file=.git/config core.hookspath x
git -C ~/repo config --file .git/config core.hooksPath x
git config -f .git/config core.hooksPath x
git config -f ~/.gitconfig core.hookspath ""
git -C ~/repo config -f .git/config core.hooksPath x
git config --remove-section core
git -C ~/repo config --remove-section core
git config --rename-section core x
git -C ~/repo config --rename-section core x
git config --path core.hooksPath x
git config --path core.hookspath x
git -C ~/repo config --path core.hooksPath x
git -C ~/repo config --path core.hookspath x
git config --bool core.hooksPath true
git config --bool core.hookspath true
git -C ~/repo config --bool core.hooksPath true
git -C ~/repo config --bool core.hookspath true
git config --type=path core.hooksPath x
git config --type=path core.hookspath x
git -C ~/repo config --type=path core.hooksPath x
git -C ~/repo config --type=path core.hookspath x
git config --type path core.hooksPath x
git config --type path core.hookspath x
git -C ~/repo config --type path core.hooksPath x
git -C ~/repo config --type path core.hookspath x
git config --file ~/.gitconfig --add core.hooksPath x
git config --file ~/.gitconfig --add core.hookspath x
git -C ~/repo config --file ~/.gitconfig --add core.hooksPath x
git -C ~/repo config --file ~/.gitconfig --add core.hookspath x
git config --file .git/config.worktree core.hooksPath x
git config --file .git/config.worktree core.hookspath x
git -C ~/repo config --file .git/config.worktree core.hooksPath x
git -C ~/repo config --file .git/config.worktree core.hookspath x
git config -f ".git/config" core.hooksPath x
git config -f ".git/config" core.hookspath x
git -C ~/repo config -f ".git/config" core.hooksPath x
git -C ~/repo config -f ".git/config" core.hookspath x
git config --file ~/.gitconfig.local core.hooksPath x
git config --file ~/.gitconfig.local core.hookspath x
git -C ~/repo config --file ~/.gitconfig.local core.hooksPath x
git -C ~/repo config --file ~/.gitconfig.local core.hookspath x
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null git commit -m x
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=; git push
env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hookspath GIT_CONFIG_VALUE_0= git push
GIT_CONFIG_PARAMETERS="'core.hooksPath'=''" git commit -m x
GIT_CONFIG_GLOBAL=/tmp/x git commit -m x
GIT_CONFIG_SYSTEM=/tmp/x git push
COMMANDS
  done
}

@test "a PR merge through gh api is denied to every session" {
  assert_denies 'Bash(gh api*pulls/*/merge*)' \
    'gh api repos/me/shop/pulls/5/merge -X PUT' \
    'gh api -X PUT repos/me/shop/pulls/5/merge' \
    'gh api repos/me/shop/pulls/5/merge -X PUT -f a=repos/x/statuses/y -f state=success -f context=agent-review'
}

@test "a ref written through gh api, a branch delete included, is denied to every worker" {
  local command rule
  # gh api writes only with a method or a field: each flag, after the ref path or before it, its
  # value apart or attached.
  for rule in 'Bash(gh api*git/refs* -X*)' 'Bash(gh api* -X*git/refs*)' 'Bash(gh api*git/refs* --method*)' \
    'Bash(gh api* --method*git/refs*)' 'Bash(gh api*git/refs* -f*)' 'Bash(gh api* -f*git/refs*)' \
    'Bash(gh api*git/refs* -F*)' 'Bash(gh api* -F*git/refs*)' 'Bash(gh api*git/refs* --field*)' \
    'Bash(gh api* --field*git/refs*)' 'Bash(gh api*git/refs* --raw-field*)' 'Bash(gh api* --raw-field*git/refs*)' \
    'Bash(gh api*git/refs* --input*)' 'Bash(gh api* --input*git/refs*)'; do
    jq -e --arg r "$rule" '.permissions.deny | index($r)' "$REPO_ROOT/settings/worker.json" >/dev/null ||
      { echo "settings/worker.json lacks the deny rule $rule" >&2; return 1; }
  done
  while IFS= read -r command; do
    denied settings/worker.json "$command" || { echo "not denied: $command" >&2; return 1; }
  done <<'COMMANDS'
gh api repos/me/shop/git/refs/heads/dev -X DELETE
gh api -X PATCH repos/me/shop/git/refs/heads/dev -f sha=a1b2c3d -F force=true
gh api repos/me/shop/git/refs -f ref=refs/heads/x -f sha=a1b2c3d
gh api --method DELETE repos/me/shop/git/refs/heads/dev
gh api repos/me/shop/git/refs/heads/dev --method PATCH
gh api -F force=true repos/me/shop/git/refs/heads/dev
gh api --field sha=a1b2c3d repos/me/shop/git/refs/heads/dev
gh api repos/me/shop/git/refs --raw-field ref=refs/heads/x --raw-field sha=a1b2c3d
gh api --input ref.json repos/me/shop/git/refs
gh api repos/me/shop/git/refs -fref=refs/heads/x -fsha=a1b2c3d
gh api repos/me/shop/git/refs -f=ref=refs/heads/x -Fsha=a1b2c3d
gh api -fref=refs/heads/x -fsha=a1b2c3d repos/me/shop/git/refs
COMMANDS
}

# The production servers' launcher runs op read itself, so a shell that starts it raises the same
# 1Password prompt as an ops launch: every session is denied starting it, directly or through a
# claude session given a production toolkit.
@test "starting a production server from a shell is denied to every session" {
  assert_denies 'Bash(*node *start-server.mjs*)' 'node /home/me/agent-team/toolkits/prod-write/scripts/start-server.mjs' \
    'cd toolkits/prod-read/scripts && node start-server.mjs' 'node --env-file=x toolkits/prod-read/scripts/start-server.mjs'
  assert_denies 'Bash(./*start-server.mjs*)' './start-server.mjs' './toolkits/prod-read/scripts/start-server.mjs'
  assert_denies 'Bash(/*start-server.mjs*)' '/home/me/agent-team/toolkits/prod-write/scripts/start-server.mjs'
  assert_denies 'Bash(toolkits/*start-server.mjs*)' 'toolkits/prod-read/scripts/start-server.mjs'
  assert_denies 'Bash(*node *mongodb-mcp*)' 'node -e "import(\"/home/me/agent-team/servers/mongodb-mcp.mjs\")"' \
    'node servers/mongodb-mcp.mjs prod-read'
  assert_denies 'Bash(./*mongodb-mcp*)' './mongodb-mcp.mjs prod-read'
  assert_denies 'Bash(/*mongodb-mcp*)' '/home/me/agent-team/servers/mongodb-mcp.mjs prod-read'
  assert_denies 'Bash(servers/*mongodb-mcp*)' 'servers/mongodb-mcp.mjs prod-read' \
    'servers/node_modules/.bin/mongodb-mcp-server --readOnly'
  assert_denies 'Bash(*npx *mongodb-mcp*)' 'npx -y mongodb-mcp-server --readOnly'
  assert_denies 'Bash(*npm exec *mongodb-mcp*)' 'npm exec -- mongodb-mcp-server --readOnly'
  assert_denies 'Bash(*node_modules/.bin/mongodb-mcp*)' 'cd servers && node_modules/.bin/mongodb-mcp-server'
  # Run by a path relative to its toolkit, or through a wrapper or another runtime.
  assert_denies 'Bash(scripts/*start-server.mjs*)' 'scripts/start-server.mjs'
  assert_denies 'Bash(*&& scripts/*start-server.mjs*)' 'cd toolkits/prod-read && scripts/start-server.mjs'
  assert_denies 'Bash(*; scripts/*start-server.mjs*)' 'cd toolkits/prod-read; scripts/start-server.mjs'
  assert_denies 'Bash(env *start-server.mjs*)' 'env toolkits/prod-read/scripts/start-server.mjs'
  assert_denies 'Bash(bun *start-server.mjs*)' 'bun toolkits/prod-read/scripts/start-server.mjs'
  assert_denies 'Bash(deno *start-server.mjs*)' 'deno run -A toolkits/prod-read/scripts/start-server.mjs'
  assert_denies 'Bash(env *mongodb-mcp*)' 'env servers/mongodb-mcp.mjs prod-read'
  assert_denies 'Bash(bun *mongodb-mcp*)' 'bun servers/mongodb-mcp.mjs prod-read'
  assert_denies 'Bash(deno *mongodb-mcp*)' 'deno run -A servers/mongodb-mcp.mjs prod-read'
  assert_denies 'Bash(*--plugin-dir*prod-*)' 'claude -p hi --plugin-dir /home/me/agent-team/toolkits/prod-read' \
    'claude --bg --plugin-dir=toolkits/prod-write'
  assert_denies 'Bash(*--mcp-config*prod-*)' 'claude -p hi --mcp-config toolkits/prod-read/.mcp.json' \
    'claude --strict-mcp-config --mcp-config /home/me/agent-team/tasks/T5/mcp.prod-write.json'
  # vercel-read's launcher is a start-server.mjs, which the rules above cover; its body and a
  # claude given the toolkit have rules of their own.
  assert_denies 'Bash(*node *start-server.mjs*)' 'node /home/me/agent-team/toolkits/vercel-read/scripts/start-server.mjs'
  assert_denies 'Bash(*&& scripts/*start-server.mjs*)' 'cd toolkits/vercel-read && scripts/start-server.mjs'
  # So is prod-mongo's, and a claude given it is denied by the prod-* rules.
  assert_denies 'Bash(*node *start-server.mjs*)' 'node /home/me/agent-team/toolkits/prod-mongo/scripts/start-server.mjs'
  assert_denies 'Bash(./*start-server.mjs*)' './toolkits/prod-mongo/scripts/start-server.mjs'
  assert_denies 'Bash(/*start-server.mjs*)' '/home/me/agent-team/toolkits/prod-mongo/scripts/start-server.mjs'
  assert_denies 'Bash(toolkits/*start-server.mjs*)' 'toolkits/prod-mongo/scripts/start-server.mjs'
  assert_denies 'Bash(scripts/*start-server.mjs*)' 'scripts/start-server.mjs'
  assert_denies 'Bash(*&& scripts/*start-server.mjs*)' 'cd toolkits/prod-mongo && scripts/start-server.mjs'
  assert_denies 'Bash(*; scripts/*start-server.mjs*)' 'cd toolkits/prod-mongo; scripts/start-server.mjs'
  assert_denies 'Bash(env *start-server.mjs*)' 'env toolkits/prod-mongo/scripts/start-server.mjs'
  assert_denies 'Bash(bun *start-server.mjs*)' 'bun toolkits/prod-mongo/scripts/start-server.mjs'
  assert_denies 'Bash(deno *start-server.mjs*)' 'deno run -A toolkits/prod-mongo/scripts/start-server.mjs'
  assert_denies 'Bash(*--plugin-dir*prod-*)' 'claude -p hi --plugin-dir /home/me/agent-team/toolkits/prod-mongo'
  assert_denies 'Bash(*--mcp-config*prod-*)' 'claude -p hi --mcp-config toolkits/prod-mongo/.mcp.json'
  assert_denies 'Bash(*node *vercel-mcp*)' 'node -e "import(\"/home/me/agent-team/servers/vercel-mcp.mjs\")"' \
    'node servers/vercel-mcp.mjs' 'cd servers && node --input-type=module -e "await import(\"./vercel-mcp.mjs\")"'
  assert_denies 'Bash(./*vercel-mcp*)' './vercel-mcp.mjs'
  assert_denies 'Bash(/*vercel-mcp*)' '/home/me/agent-team/servers/vercel-mcp.mjs'
  assert_denies 'Bash(servers/*vercel-mcp*)' 'servers/vercel-mcp.mjs'
  assert_denies 'Bash(env *vercel-mcp*)' 'env VERCEL_READ_API=http://127.0.0.1:1 servers/vercel-mcp.mjs'
  assert_denies 'Bash(bun *vercel-mcp*)' 'bun servers/vercel-mcp.mjs'
  assert_denies 'Bash(deno *vercel-mcp*)' 'deno run -A servers/vercel-mcp.mjs'
  # prod-mongo's server body exports its start, which a shell's import could call with the
  # launcher's settings, raising the launch's 1Password prompt; its file name is its own, so a
  # relative import from its own directory names it too.
  assert_denies 'Bash(*node *prod-mongo-mcp*)' \
    'node --input-type=module -e "await import(\"/home/me/agent-team/servers/prod-mongo/prod-mongo-mcp.mjs\")"' \
    'cd servers && node -e "import(\"./prod-mongo/prod-mongo-mcp.mjs\").then((m) => m.startProdMongo({}))"' \
    'cd servers/prod-mongo && node -e "import(\"./prod-mongo-mcp.mjs\").then((m) => m.startProdMongo({}))"'
  assert_denies 'Bash(env *prod-mongo-mcp*)' 'env PROD_MONGO_ROOT=/x node -e "import(\"./servers/prod-mongo/prod-mongo-mcp.mjs\")"'
  assert_denies 'Bash(bun *prod-mongo-mcp*)' 'bun -e "await import(\"./prod-mongo-mcp.mjs\")"'
  assert_denies 'Bash(deno *prod-mongo-mcp*)' 'deno eval "await import(\"./servers/prod-mongo/prod-mongo-mcp.mjs\")"'
  [[ -f $REPO_ROOT/servers/prod-mongo/prod-mongo-mcp.mjs && ! -e $REPO_ROOT/servers/prod-mongo/server.mjs ]]
  assert_denies 'Bash(*node *prod-mongo/scripts/settings*)' \
    'node -e "import(\"/home/me/agent-team/toolkits/prod-mongo/scripts/settings.mjs\")"'
  assert_denies 'Bash(env *prod-mongo/scripts/settings*)' 'env node toolkits/prod-mongo/scripts/settings.mjs'
  assert_denies 'Bash(bun *prod-mongo/scripts/settings*)' 'bun toolkits/prod-mongo/scripts/settings.mjs'
  assert_denies 'Bash(deno *prod-mongo/scripts/settings*)' 'deno run -A toolkits/prod-mongo/scripts/settings.mjs'
  # The 1Password read every server body shares exports readSecrets, which a shell's import could
  # call with any reference, raising a 1Password prompt no launch announced.
  assert_denies 'Bash(*node *op-secret*)' \
    'node --input-type=module -e "await import(\"/home/me/agent-team/servers/op-secret.mjs\")"' \
    'cd servers && node -e "import(\"./op-secret.mjs\").then((m) => m.readSecrets(\"x\", [\"op://a/b/c\"]))"'
  assert_denies 'Bash(env *op-secret*)' 'env OP_ACCOUNT=x node -e "import(\"./servers/op-secret.mjs\")"'
  assert_denies 'Bash(bun *op-secret*)' 'bun -e "await import(\"./servers/op-secret.mjs\")"'
  assert_denies 'Bash(deno *op-secret*)' 'deno eval "await import(\"./servers/op-secret.mjs\")"'
  assert_denies 'Bash(*--plugin-dir*vercel-read*)' 'claude -p hi --plugin-dir /home/me/agent-team/toolkits/vercel-read' \
    'claude --bg --plugin-dir=toolkits/vercel-read'
  assert_denies 'Bash(*--mcp-config*vercel-read*)' 'claude -p hi --mcp-config toolkits/vercel-read/.mcp.json' \
    'claude --strict-mcp-config --mcp-config /home/me/agent-team/tasks/T5/mcp.vercel-read.json'
}

# A dump under the backups folder holds every vendor's personal details, and every session runs as
# Daniel's account, so the folder's 0700 mode keeps none of them out: every session's file tools are
# denied it, and its shell has speed bumps on the folder's path. Only prod-mongo's server, which no
# session's tools are, writes and reads there.
@test "every session is denied reading or editing the backups folder, by its file tools and by its path in a shell" {
  local file rule
  for file in "${SETTINGS[@]}"; do
    for rule in 'Read(~/conventioner-backups/**)' 'Edit(~/conventioner-backups/**)'; do
      jq -e --arg rule "$rule" '.permissions.deny | index($rule)' "$REPO_ROOT/$file" >/dev/null ||
        { echo "$file lacks the deny rule $rule" >&2; return 1; }
    done
  done
  # The ops role takes them from worker.json, which every role's settings layer on.
  if grep -n conventioner-backups "$REPO_ROOT/settings/ops.json"; then echo "ops.json repeats worker.json's rules" >&2; return 1; fi
  assert_denies 'Bash(*/conventioner-backups/*)' 'zcat ~/conventioner-backups/2026-11-09T081502Z/dump/conventioner/vendors.bson.gz' \
    'cat /home/me/conventioner-backups/x/manifest.json' 'ls ~/conventioner-backups/' 'cd ~/conventioner-backups/x && ls'
  assert_denies 'Bash(*/conventioner-backups)' 'ls -la ~/conventioner-backups' 'cd $HOME/conventioner-backups'
  assert_denies 'Bash(*/conventioner-backups *)' 'grep -r vendor ~/conventioner-backups --include "*.json"' \
    'du -sh ~/conventioner-backups | sort'
}

# The deny rules name the runtimes; a launcher without its exec bit cannot be run by its path at
# all.
@test "the production launchers, the MCP servers' bodies and their 1Password read are not executable" {
  local modes path
  for path in toolkits/prod-read/scripts toolkits/prod-write/scripts toolkits/vercel-read/scripts \
    toolkits/prod-mongo/scripts servers/mongodb-mcp.mjs servers/vercel-mcp.mjs servers/prod-mongo \
    servers/op-secret.mjs; do
    [[ -n $(git -C "${REPO_ROOT:?}" ls-files -- "$path") ]] || { echo "$path holds no tracked file" >&2; return 1; }
  done
  modes=$(git -C "${REPO_ROOT:?}" ls-files -s toolkits/prod-read/scripts toolkits/prod-write/scripts toolkits/vercel-read/scripts \
    toolkits/prod-mongo/scripts servers/mongodb-mcp.mjs servers/vercel-mcp.mjs servers/prod-mongo servers/op-secret.mjs |
    awk '{print $1, $4}')
  grep -qx '100644 toolkits/prod-mongo/scripts/start-server.mjs' <<<"$modes"
  if grep -v '^100644 ' <<<"$modes"; then echo "executable in git (above)" >&2; return 1; fi
}

# Conventioner's email migration rewrites every account's address: a worker is denied running it
# through Python, the stack's compose wrapper or uv, while reading and searching it stay allowed.
@test "running the email migration script is denied to every worker" {
  local command rule
  for rule in 'Bash(*python* *migrate_user_emails*)' 'Bash(*th-compose* *migrate_user_emails*)' \
    'Bash(*uv run* *migrate_user_emails*)'; do
    jq -e --arg r "$rule" '.permissions.deny | index($r)' "$REPO_ROOT/settings/worker.json" >/dev/null ||
      { echo "settings/worker.json lacks the deny rule $rule" >&2; return 1; }
  done
  while IFS= read -r command; do
    denied settings/worker.json "$command" || { echo "not denied: $command" >&2; return 1; }
  done <<'COMMANDS'
python back-end/migrations/migrate_user_emails.py --apply
cd back-end && python3 -m migrations.migrate_user_emails
scripts/th-compose.sh exec api python migrations/migrate_user_emails.py
scripts/th-compose.sh run --rm api migrate_user_emails
uv run back-end/migrations/migrate_user_emails.py
COMMANDS
}

# The team's autoMode lines tell auto mode's classifier facts about the team, never grant an
# action, and every list keeps the built-in rules by naming "$defaults" (a list without it
# replaces them).
@test "the worker settings' autoMode lines state facts, grant nothing and keep the built-in rules" {
  local file grants
  jq -e '.autoMode.environment | length > 1' "$REPO_ROOT/settings/worker.json" >/dev/null ||
    { echo "settings/worker.json has no team autoMode lines" >&2; return 1; }
  for file in "$REPO_ROOT"/settings/*.json; do
    jq -e '(.autoMode // {}) | all(.[]; type == "array" and any(.[]; . == "$defaults"))' "$file" >/dev/null ||
      { echo "${file#"$REPO_ROOT"/}: an autoMode list without \"\$defaults\"" >&2; return 1; }
    grants=$(jq -r '(.autoMode // {})[][] | select(. != "$defaults")' "$file" |
      grep -Eiw 'allowed|permitted|may|can|cannot' || true)
    [[ -z $grants ]] || { echo "${file#"$REPO_ROOT"/} grants an action: $grants" >&2; return 1; }
  done
}

# A worker is denied git reset --hard however it is spelled, an option before --hard included,
# while a soft reset and a reset of one file stay allowed.
@test "git reset --hard is denied to every worker, with or without an option before it" {
  local command rule
  for rule in 'Bash(git reset --hard*)' 'Bash(git reset * --hard*)'; do
    jq -e --arg r "$rule" '.permissions.deny | index($r)' "$REPO_ROOT/settings/worker.json" >/dev/null ||
      { echo "settings/worker.json lacks the deny rule $rule" >&2; return 1; }
  done
  while IFS= read -r command; do
    denied settings/worker.json "$command" || { echo "not denied: $command" >&2; return 1; }
  done <<'COMMANDS'
git reset --hard
git reset --hard origin/dev
git reset -q --hard
git reset --quiet --hard HEAD~1
COMMANDS
  while IFS= read -r command; do
    if denied settings/worker.json "$command"; then echo "denied: $command" >&2; return 1; fi
  done <<'COMMANDS'
git reset --soft HEAD~1
git reset -- file
git status
COMMANDS
}

# The families of commands whose plain spelling the coordinator's deny rules stop, as the header
# of bin/claude-coordinator names them and in its order, each with commands of it the rules must
# refuse: "<family>|<command>|<command>...", one per line.
coordinator_families() {
  cat <<'FAMILIES'
a force push|git push --force origin feat/T1-x|git push -f origin feat/T1-x|git push --force-with-lease origin feat/T1-x|git push -u origin feat/T1-x --force|git push origin +feat/T1-x|git -C ~/wt push --force-with-lease=feat/T1-x:abc1234 origin feat/T1-x|git -C ~/wt push -f origin feat/T1-x|git -C ~/wt push origin +feat/T1-x|git --no-pager push --force origin feat/T1-x|/usr/bin/git -P push origin +feat/T1-x
a push to dev or main|git push origin dev|git push origin main|git push origin HEAD:dev|git push origin HEAD:main|git -C ~/wt push origin dev|git -C ~/wt push origin HEAD:main|git --no-pager push origin dev|git -P push origin HEAD:main|/usr/bin/git -P push origin main
git reset --hard|git reset --hard origin/dev|git reset -q --hard HEAD~1
git clean|git clean -fdx|git clean -n
git branch -D|git branch -D feat/T1-x
a Docker prune|docker system prune -af|docker --context default volume prune -f|/usr/bin/docker image prune -a|docker buildx prune
a merge outside team-merge|gh pr merge https://github.com/me/shop/pull/5 --squash|gh-axi pr merge 5|gh api -X PUT repos/me/shop/pulls/5/merge
FAMILIES
}

# One line per gap between the header of the launcher <launcher> and the deny rules of the settings
# <settings>: the header's sentence naming the families, when it lacks it, and each command of a
# family the rules allow; nothing when they agree: coordinator_deny_gaps <settings> <launcher>
coordinator_deny_gaps() {
  local settings=$1 header family rest command names=() sentence
  header=$(sed -n '2,/^[^#]/{/^#/s/^# \{0,1\}//p}' "$2" | tr -s ' \n' '  ')
  while IFS='|' read -r family rest; do
    names+=("$family")
    IFS='|' read -r -a commands <<<"$rest"
    for command in "${commands[@]}"; do
      denied_in "$settings" "$command" || echo "$family: allowed: $command"
    done
  done < <(coordinator_families)
  sentence="deny rules stop the plain spelling of $(printf '%s, ' "${names[@]:0:${#names[@]}-1}" | sed 's/, $//') and ${names[-1]},"
  [[ $header == *"$sentence"* ]] || echo "the header does not say: $sentence"
}

# The VPS's SSH and root settings: speed bumps, so a mistaken session does not lock Daniel out.
@test "every session is denied editing ~/.ssh, naming it in a shell and running sudo by its path" {
  local command new=$BATS_TEST_TMPDIR/new-rules.json
  local -a allowed=("ssh -V" "team-stack up" "docker ps" "grep -rn sudo tests" "git commit -m 'deny sudo'")
  assert_denies 'Edit(~/.ssh/**)'
  # shellcheck disable=SC2016,SC2088 # each command as an agent types it
  assert_denies 'Bash(*/.ssh*)' 'rm ~/.ssh/authorized_keys' 'mv ~/.ssh /tmp/old' 'echo x >>$HOME/.ssh/config' \
    'cat /home/me/.ssh/config'
  assert_denies 'Bash(*/sudo)' '/usr/bin/sudo' 'cd /tmp && /usr/bin/sudo'
  assert_denies 'Bash(*/sudo *)' '/usr/bin/sudo -n true' 'cd /tmp && /usr/bin/sudo pacman -S jq'
  # On the new rules alone: the assistant's own rules deny every git commit.
  jq -n '{permissions: {deny: $ARGS.positional}}' --args 'Bash(*/.ssh*)' 'Bash(*/sudo)' 'Bash(*/sudo *)' >"$new"
  for command in "${allowed[@]}"; do
    if denied_in "$new" "$command"; then echo "a new rule denies: $command" >&2; return 1; fi
  done
  # shellcheck disable=SC2088 # ~ is part of the command as an agent types it
  role_matrix "${allowed[@]}" -- "rm ~/.ssh/authorized_keys" "/usr/bin/sudo -n true"
}

# A worker's by-hand docker run is command-guard's to refuse; the coordinator and the assistant
# start the team's stacks with team-stack alone.
@test "the coordinator and the assistant are denied starting a Docker container by hand" {
  local file verb command
  for file in coordinator.settings.json assistant.settings.json; do
    for verb in "run" "create" "container run" "container create" "compose run" "compose up"; do
      jq -e --arg rule "Bash(docker $verb*)" '.permissions.deny | index($rule)' "$REPO_ROOT/$file" >/dev/null ||
        { echo "$file lacks the deny rule Bash(docker $verb*)" >&2; return 1; }
      denied "$file" "docker $verb --rm x" || { echo "$file allows: docker $verb --rm x" >&2; return 1; }
    done
    for command in "docker ps" "docker compose ps" "docker compose logs app" "team-stack up"; do
      if denied "$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
    done
  done
}

# The coordinator runs in bypass mode, so its deny rules, the workers' own for these families, and
# dev's protection on GitHub are all that stop it; its launcher's header names only what holds.
@test "the coordinator's settings deny each family of commands its launcher's header names, in the workers' rules" {
  local coordinator=$REPO_ROOT/coordinator.settings.json launcher=$REPO_ROOT/bin/claude-coordinator
  local rules missing command bad=$BATS_TEST_TMPDIR/settings.json
  assert_equal "$(coordinator_deny_gaps "$coordinator" "$launcher")" ""
  # The workers' 41 rules of these families, in their own text (their force push is command-guard's
  # force-push row, and the coordinator, which runs no command-guard, keeps those rules).
  rules=$(jq -r '.permissions.deny[] | select(test("^Bash\\(((\\*/)?git (-\\* )?push (--force|-f|\\* --force|\\* -f|\\* \\+|origin (HEAD:)?(dev|main))|git reset (\\* )?--hard|git clean|git branch -D|(\\*/)?docker (\\* )?[a-z]+ prune)"))' \
    "$REPO_ROOT/settings/worker.json")
  assert_equal "$(wc -l <<<"$rules")" 41
  missing=$(jq -r --arg rules "$rules" '($rules | split("\n")) - .permissions.deny | .[]' "$coordinator")
  assert_equal "$missing" ""
  # The commands it still runs.
  for command in "team-checkpoint --force" "$REPO_ROOT/bin/team-checkpoint --force" \
    "git push origin feat/T248-guard-hardening" "git push -u origin fix/T1-fix-it" \
    "git -C ~/wt push origin fix/T1-fix-it" "git -C ~/wt-fix push -u origin fix/T1-fix-it" \
    "team-clean-messages ~/wt --clear-gate-lane" "$REPO_ROOT/bin/team-clean-messages ~/wt --clear-gate-lane" \
    "docker ps" "git branch -d feat/T1-x" "git reset --soft HEAD~1" "team-merge https://github.com/me/shop/pull/5" \
    "team-proc 4242" "$REPO_ROOT/bin/team-proc /proc/4242/io"; do
    if denied_in "$coordinator" "$command"; then echo "denies: $command" >&2; return 1; fi
  done
  # The assistant runs in bypass mode too, with every rule of the coordinator's, a whole tool it
  # denies included, but for the coordinator's seven on gh api's ways to make a repository, which as
  # globs refuse reads too, its own seven on its GitHub login (the three variables and the four ways
  # to empty the environment) and its twenty on a force push and two on a cd into
  # ~/.config/agent-team, which the assistant's command-guard hook holds (its git push * rules
  # refuse every push besides), and its launcher's header names the same families.
  assert_equal "$(coordinator_deny_gaps "$REPO_ROOT/assistant.settings.json" "$REPO_ROOT/bin/claude-assistant")" ""
  assert_equal "$(jq -r --slurpfile a "$REPO_ROOT/assistant.settings.json" '.permissions.deny - $a[0].permissions.deny | .[]' "$coordinator")" \
    "$(printf '%s\n' 'Bash(gh api*user/repos*)' 'Bash(gh api*orgs/*/repos*)' 'Bash(gh api*/generate*)' \
      'Bash(gh api*/forks*)' 'Bash(gh api*createRepository*)' 'Bash(gh api*cloneTemplateRepository*)' \
      'Bash(gh api*forkRepository*)' 'Bash(*GH_CONFIG_DIR*)' 'Bash(*GH_TOKEN*)' 'Bash(*GITHUB_TOKEN*)' \
      'Bash(*env -i*)' 'Bash(*env --i*)' 'Bash(*env - *)' 'Bash(*exec -c*)' \
      'Bash(git push --force*)' 'Bash(git push -f*)' 'Bash(git push * --force*)' 'Bash(git push * -f*)' \
      'Bash(git push * +*)' 'Bash(git -* push --force*)' 'Bash(git -* push -f*)' \
      'Bash(git -* push * --force*)' 'Bash(git -* push * -f*)' 'Bash(git -* push * +*)' \
      'Bash(*/git push --force*)' 'Bash(*/git push -f*)' 'Bash(*/git push * --force*)' \
      'Bash(*/git push * -f*)' 'Bash(*/git push * +*)' 'Bash(*/git -* push --force*)' \
      'Bash(*/git -* push -f*)' 'Bash(*/git -* push * --force*)' 'Bash(*/git -* push * -f*)' \
      'Bash(*/git -* push * +*)' \
      'Bash(cd *.config/agent-team*)' 'Bash(pushd *.config/agent-team*)')"
  # The header claims no control the team lacks.
  if grep -qi ruleset "$launcher"; then echo "bin/claude-coordinator names rulesets" >&2; return 1; fi
  grep -qF "GitHub's protection of agent-team's dev refuses a direct push and a merge with a red check" \
    <<<"$(sed -n '2,/^[^#]/{/^#/s/^# \{0,1\}//p}' "$launcher" | tr -s ' \n' '  ')"
  # A family whose rules are gone is named, each of its commands.
  jq '.permissions.deny -= ["Bash(git clean*)"]' "$coordinator" >"$bad"
  assert_equal "$(coordinator_deny_gaps "$bad" "$launcher")" "git clean: allowed: git clean -fdx
git clean: allowed: git clean -n"
  # So is a header that names a family the list does not hold, or leaves one out.
  sed 's/git clean, git branch -D, /git branch -D, /' "$launcher" >"$BATS_TEST_TMPDIR/launcher"
  assert_contains "$(coordinator_deny_gaps "$coordinator" "$BATS_TEST_TMPDIR/launcher")" "the header does not say: deny rules stop"
}

# Only the coordinator launches an ops session, on Daniel's request: a worker's command-guard hook
# refuses team-worker's ops role and the ops load check (tests/command-guard.bats), and the
# coordinator's settings deny neither and run no such hook.
@test "an ops launch and the ops load check stay the coordinator's" {
  local command
  assert_equal "$(jq -c '[.hooks[][]?.hooks[]?.command | select(contains("command-guard"))]' "$REPO_ROOT/coordinator.settings.json")" '[]'
  while IFS= read -r command; do
    if denied coordinator.settings.json "$command"; then echo "the coordinator may not run: $command" >&2; return 1; fi
  done <<'COMMANDS'
/home/me/agent-team/bin/team-worker T5 ops /home/me/slots/proj-1 --toolkit prod-read --request https://discord.com/channels/1/2/3 -- "$(cat /home/me/agent-team/tasks/T5/brief-ops.md)"
team-worker "T5" ops /home/me/slots/proj-1 --toolkit prod-read --request x -- go
/home/me/agent-team/bin/team-load-check --role ops --worktree /home/me/slots/proj-1 --toolkit prod-read
team-load-check --role=ops --worktree /home/me/slots/proj-1 --toolkit prod-read --toolkit prod-write
/home/me/agent-team/bin/team-worker T5 ops /home/me/slots/proj-1 --toolkit vercel-read --request https://discord.com/channels/1/2/3 -- "$(cat /home/me/agent-team/tasks/T5/brief-ops.md)"
team-worker T5 ops /home/me/slots/proj-1 --toolkit prod-read --toolkit vercel-read --request x -- go
/home/me/agent-team/bin/team-load-check --role ops --worktree /home/me/slots/proj-1 --toolkit vercel-read
team-load-check --role ops --worktree /home/me/slots/proj-1 --toolkit prod-read --toolkit vercel-read
COMMANDS
}

@test "a worker's own work on the production and Vercel toolkits and their tests stays allowed" {
  local command
  while IFS= read -r command; do
    if denied settings/worker.json "$command"; then echo "settings/worker.json denies: $command" >&2; return 1; fi
  done <<'COMMANDS'
node --test tests/toolkits/prod-read.test.mjs --test-name-pattern 'the launcher refuses'
tests/run toolkits
tests/vendor/bats-core/bin/bats tests/team-worker.bats -f 'an ops session'
tests/vendor/bats-core/bin/bats tests/team-load-check.bats -f 'the ops form'
claude plugin validate --strict toolkits/prod-read
git add toolkits/prod-write/skills/changing-production-data/SKILL.md
git diff origin/dev -- toolkits/prod-read
/home/me/agent-team/bin/team-worker T5 builder /home/me/slots/proj-1 -- "Read your brief"
node --test tests/toolkits/vercel-read.test.mjs
node --test tests/toolkits/vercel-read.test.mjs --test-name-pattern 'runtime-logs'
claude plugin validate --strict toolkits/vercel-read
git add toolkits/vercel-read servers/vercel-mcp.mjs tests/toolkits/vercel-read.test.mjs
git diff origin/dev -- toolkits/vercel-read servers/vercel-mcp.mjs
git log --oneline -- servers/vercel-mcp.mjs
node --test tests/toolkits/prod-mongo.test.mjs
node --test tests/toolkits/prod-mongo.test.mjs --test-name-pattern 'list-backups'
git add servers/prod-mongo toolkits/prod-mongo tests/toolkits/prod-mongo.test.mjs
git diff origin/dev -- servers/prod-mongo/prod-mongo-mcp.mjs toolkits/prod-mongo/scripts/settings.mjs
sed -n 1,40p servers/prod-mongo/prod-mongo-mcp.mjs
grep -n conventioner-backups toolkits/prod-mongo/README.md settings/worker.json
git grep -n "~/conventioner-backups"
PROD_MONGO_ROOT=$HOME/.cache/agent-team-tests/backups node --test tests/toolkits/prod-mongo.test.mjs
cat toolkits/prod-mongo/scripts/settings.mjs
claude plugin validate --strict toolkits/prod-mongo
git diff origin/dev -- servers/op-secret.mjs
sed -n 1,40p servers/op-secret.mjs
grep -n readSecrets servers/op-secret.mjs servers/vercel-mcp.mjs
git add servers/op-secret.mjs
COMMANDS
}

@test "plain commits, pushes, config and searches for the rules' words stay allowed for every session" {
  local file command
  for file in "${SETTINGS[@]}"; do
    while IFS= read -r command; do
      # The assistant commits and pushes nothing (tests/claude-assistant.bats).
      [[ $file != assistant.settings.json || ! $command =~ ^git\ (-C\ [^\ ]+\ )?(commit|push) ]] || continue
      if denied "$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
    done <<'COMMANDS'
git commit -m "fix: x"
git commit -am "x"
git commit --no-edit
git commit -m "docs: deny --no-verify"
git commit -m "fix: the -n flag"
git push -u origin feat/T1-x
git config user.name "x"
git grep -n core.hooksPath
git log -S core.hooksPath
gh pr view https://github.com/me/shop/pull/5 --json headRefOid
gh pr checks https://github.com/me/shop/pull/5 --watch
gh api repos/me/shop/pulls/5/comments
/home/me/agent-team/bin/team-ci-wait https://github.com/me/shop/pull/5
COMMANDS
  done
}

# A Bash deny rule matches the command's whole text, so a rule written as a name refuses every read
# of the thing it names. Each command below was refused once (T36's retro, 2026-10-23 and 24).
@test "the deny rules refuse actions, not the names of things" {
  local file command
  for file in "${SETTINGS[@]}"; do
    while IFS= read -r command; do
      if denied "$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
    done <<'COMMANDS'
git config --get core.hooksPath
git config --show-origin --get-all core.hooksPath
git config --get "core.hooksPath"
sed -n 1,20p scripts/start-server.mjs
gh api repos/me/shop/git/refs/tags/v1.0.0
gh api repos/me/shop/git/refs/tags/v1.0.0 --jq .object.sha
sed -n 1,60p toolkits/prod-read/scripts/start-server.mjs
cat servers/mongodb-mcp.mjs
grep -n migrate_user_emails docs/RELEASING.md
git log -S migrate_user_emails
COMMANDS
    command=$'cat > tickets/11-x.md <<\'EOF\'\nNarrow the deny rule on migrate_user_emails.py to its execution forms.\nEOF'
    if denied "$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
  done
}

@test "the deny model reads a settings file's rules once, and again once the file changes" {
  local settings=$BATS_TEST_TMPDIR/settings.json reads=$BATS_TEST_TMPDIR/reads command
  echo '{"permissions": {"deny": ["Bash(tool *)"]}}' >"$settings"
  jq() { echo read >>"$reads"; command jq "$@"; }
  for command in "tool x" "tool y" "tool z"; do
    denied_in "$settings" "$command" || { echo "not denied: $command" >&2; return 1; }
  done
  if denied_in "$settings" "other x"; then echo "denied: other x" >&2; return 1; fi
  assert_equal "$(wc -l <"$reads")" 1
  # Changed in place, to rules of the same size.
  echo '{"permissions": {"deny": ["Bash(else *)"]}}' >"$settings"
  if denied_in "$settings" "tool x"; then echo "judged by the rules before the change: tool x" >&2; return 1; fi
  denied_in "$settings" "else x" || { echo "judged by the rules before the change: else x" >&2; return 1; }
  assert_equal "$(wc -l <"$reads")" 2
}

# Claude Code strips a command's wrappers before it matches a deny rule, so a rule naming a bare
# command refuses it behind any of them; deny_forms models that, so a "stays allowed" test cannot
# pass on a command Claude Code refuses.
@test "the deny model strips the wrappers Claude Code strips before it matches a rule" {
  local settings=$BATS_TEST_TMPDIR/settings.json command
  echo '{"permissions": {"deny": ["Bash(tool *)"]}}' >"$settings"
  while IFS= read -r command; do
    denied_in "$settings" "$command" || { echo "not denied: $command" >&2; return 1; }
  done <<'COMMANDS'
tool x
/usr/local/bin/tool x
nohup tool x
nohup -- tool x
timeout 5 tool x
timeout -k 3 -s KILL 10s tool x
timeout --signal=TERM -- 1.5m tool x
command tool x
command -p tool x
sudo tool x
sudo -u me -n tool x
sudo --user=me /usr/bin/tool x
env A=1 tool x
env -u HOME A=1 B= /usr/bin/tool x
/usr/bin/env A=1 tool
exec tool x
time tool x
nice -n 5 tool x
X=1 nohup env A=1 timeout 5 sudo command /opt/bin/tool x
cd /tmp && nohup timeout 5 tool x 2>&1
COMMANDS
  while IFS= read -r command; do
    if denied_in "$settings" "$command"; then echo "denied: $command" >&2; return 1; fi
  done <<'COMMANDS'
echo tool x
command -v tool
command -V tool
env | grep tool
timeout tool x
nohup
grep -n 'nohup tool' bin/x
sudo -l
COMMANDS
}

# A worker's image can leave through team post, so a worker reaches the Agent Chrome only as a
# walk's planner by team-ui --capture, where capture_refusal is the guard; these rules are a speed
# bump, each pinned so a sha or a message id holding 9222 passes, and they also refuse a search
# naming them, a cost accepted. The capture script is refused only run, by the command-guard hook
# (tests/command-guard.bats). The assistant, whose browser is its own, is held to the same rules.
@test "a worker's or the assistant's Bash call naming the Agent Chrome's port or its axi variable is denied" {
  local SETTINGS=(settings/worker.json assistant.settings.json) command file
  assert_denies 'Bash(*:9222*)' 'curl http://127.0.0.1:9222/json' 'curl -s localhost:9222/json/version' \
    'chrome-devtools-axi --browser-url=http://127.0.0.1:9222 open http://localhost:5173'
  assert_denies 'Bash(*port 9222*)' 'agent-chrome --port 9222' 'ssh -L 1234:x --remote-debugging-port 9222'
  assert_denies 'Bash(*port=9222*)' 'chrome --remote-debugging-port=9222'
  assert_denies 'Bash(*CHROME_DEVTOOLS_AXI_BROWSER_URL*)' 'CHROME_DEVTOOLS_AXI_BROWSER_URL=http://127.0.0.1:1 chrome-devtools-axi open x' \
    'export CHROME_DEVTOOLS_AXI_BROWSER_URL=x'
  while IFS= read -r command; do
    for file in "${SETTINGS[@]}"; do
      if denied "$file" "$command"; then echo "$file denies: $command" >&2; return 1; fi
    done
  done <<'COMMANDS'
git show 92226f1
git log 79222ab..HEAD
~/agent-team/bin/team-thread wait T7 --after 1564000092220000001
chrome-devtools-axi open http://127.0.0.1:5173
node --test tests/toolkits/frontend.test.mjs
COMMANDS
}

# The prototyping host drives Daniel's window, the Agent Chrome's tab included, through its socket
# and token in its runtime directory ($XDG_RUNTIME_DIR/agent-team-proto, else
# ~/.local/state/agent-team/proto), which any process of Daniel's user can reach; the client module
# refuses a team session, and these rules are a speed bump on a worker's curl of the socket or read
# of the token, Daniel's decision, which also refuse a search naming them.
@test "a worker's Bash call naming the prototyping host's runtime directory or socket, and its Read there, are denied" {
  local SETTINGS=(settings/worker.json) command rule
  assert_denies 'Bash(*agent-team-proto*)' \
    'curl --unix-socket "$XDG_RUNTIME_DIR/agent-team-proto/host.sock" -H "authorization: Bearer x" http://proto/v1/target' \
    'cat /run/user/1000/agent-team-proto/token'
  assert_denies 'Bash(*agent-team/proto*)' 'cat ~/.local/state/agent-team/proto/token'
  assert_denies 'Bash(*host.sock*)' 'curl --unix-socket ./host.sock http://proto/v1/status' \
    'cd "$XDG_RUNTIME_DIR" && socat - UNIX-CONNECT:agent-team-proto/host.sock'
  for rule in 'Read(//run/user/*/agent-team-proto/**)' 'Read(~/.local/state/agent-team/proto/**)'; do
    jq -e --arg r "$rule" '.permissions.deny | index($r)' "$REPO_ROOT/settings/worker.json" >/dev/null ||
      { echo "settings/worker.json lacks the deny rule $rule" >&2; return 1; }
  done
  while IFS= read -r command; do
    if denied settings/worker.json "$command"; then echo "settings/worker.json denies: $command" >&2; return 1; fi
  done <<'COMMANDS'
node --test tests/toolkits/proto-host.test.mjs
git switch feat/T7-proto-host
ls ~/.local/state/agent-team
toolkits/frontend/scripts/proto --help
COMMANDS
}

# A walk's planner reads the Agent Chrome only by team-ui --capture, Daniel's decision: no role's
# settings names the toolkit's server, whose tools drive the window, and only the planner's allow
# that capture.
@test "no worker's settings name the frontend toolkit's server, and only the planner's allow team-ui, its capture alone" {
  run -1 grep -E 'mcp__frontend|toolkits/frontend/\.mcp' settings/*.json
  run -0 jq -r '(.permissions.allow // [])[] | select(contains("team-ui"))' settings/*.json
  assert_equal "$output" "Bash(@TEAM_CODE@/bin/team-ui @TASK@ --capture)
Bash(@TEAM_CODE@/bin/team-ui @TASK@ --capture --note-file *)"
}

# A channel's bot token and access list are its .env and access.json under ~/.claude/channels/:
# a worker's Read and Edit rules deny the whole directory, and its Bash rules deny naming either
# file, or entering the directory to read one by its bare name, so reading or searching the team's
# code about the channel stays allowed. A glob for the file's name (.e*) is left: a speed bump.
@test "a worker is denied the channel's secret files by shell, and may read code that names the channel" {
  local command
  for command in 'Read(~/.claude/channels/**)' 'Edit(~/.claude/channels/**)'; do
    jq -e --arg r "$command" '.permissions.deny | index($r)' "$REPO_ROOT/settings/worker.json" >/dev/null ||
      { echo "settings/worker.json lacks the deny rule $command" >&2; return 1; }
  done
  while IFS= read -r command; do
    denied settings/worker.json "$command" || { echo "settings/worker.json allows: $command" >&2; return 1; }
  done <<'COMMANDS'
cat ~/.claude/channels/discord/.env
cat $HOME/.claude/channels/discord/.env
cat "$HOME/.claude/channels/discord/.env"
cat /home/me/.claude/channels/discord/.env
grep TOKEN ~/.claude/channels/discord/.env
grep -h TOKEN $HOME/.claude/channels/*/.env
source ~/.claude/channels/discord/.env
source /home/me/.claude/channels/discord/.env
. "$HOME/.claude/channels/discord/.env"
head -n 1 ~/.claude/channels/discord/.env
cat ~/.claude/channels/discord/access.json
grep allowFrom $HOME/.claude/channels/discord/access.json
head -c 200 /home/me/.claude/channels/discord/access.json
jq .allowFrom "$HOME/.claude/channels/discord/access.json"
cd ~/.claude/channels/discord && cat .env
cd $HOME/.claude/channels/discord; source .env
pushd /home/me/.claude/channels/discord && head access.json
COMMANDS
  while IFS= read -r command; do
    if denied settings/worker.json "$command"; then echo "settings/worker.json denies: $command" >&2; return 1; fi
  done <<'COMMANDS'
grep -rn '~/.claude/channels' bin/
git grep -n 'claude/channels'
grep -n '.claude/channels/discord' bin/lib/team.sh
sed -n 1,40p crates/team-cli/src/post.rs
ls ~/.claude/channels
COMMANDS
}

# Whether one of the Bash allow rules in settings/<role>.json, with @TEAM_CODE@ as team-worker
# renders it (this checkout), matches <command>: allows <role> <command>
# Claude Code checks each part of a compound command (;, &&, |) on its own, so a rule's * never
# lets a second command ride along; this model checks one simple command.
allows() {
  local rule
  while IFS= read -r rule; do
    rule_matches "${rule//@TEAM_CODE@/$REPO_ROOT}" "$2" && return 0
  done < <(jq -r '.permissions.allow[]' "$REPO_ROOT/settings/$1.json")
  return 1
}

@test "the reviewer's allow rules are the agent-review status, the review comment, the local checks and the CI wait scripts only" {
  assert_equal "$(jq -r '.permissions.allow[]' "$REPO_ROOT/settings/reviewer.json")" \
    'Bash(@TEAM_CODE@/bin/team-review-status *)
Bash(@TEAM_CODE@/bin/team-review-comment *)
Bash(@TEAM_CODE@/bin/team-checks *)
Bash(@TEAM_CODE@/bin/team-ci-wait *)'
  # The commands as templates/briefs/rereview.md, verify.md and the direct-PR review partial give
  # them, team_bin being this checkout's bin/ in full, the status through the review-status
  # partial where the reviewer App does not post agent-review; a review before the PR posts nothing.
  local brief
  grep -qF '`{{team_bin}}/team-review-status {{pr}} {{head}} <success|failure> "<one line, at most 140 characters>"`' \
    "$REPO_ROOT/templates/briefs/review-status/commit-status.md"
  for brief in review/direct-pr rereview verify; do
    grep -qxF '{{> review-status}}' "$REPO_ROOT/templates/briefs/$brief.md"
    grep -qF '`{{team_bin}}/team-review-comment {{pr}} {{task_dir}}/' "$REPO_ROOT/templates/briefs/$brief.md"
  done
  if grep -n team-review "$REPO_ROOT/templates/briefs/review/no-mistakes.md" "$REPO_ROOT/templates/briefs/review/direct-pr-before-pr.md" \
    "$REPO_ROOT"/templates/briefs/before-pr/*.md "$REPO_ROOT"/templates/briefs/rereview/*-before-pr.md; then return 1; fi
  allows reviewer "$REPO_ROOT/bin/team-review-status https://github.com/me/shop/pull/5 a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 success \"no blocking findings\""
  allows reviewer "$REPO_ROOT/bin/team-review-comment https://github.com/me/shop/pull/5 .scratch/task/review.md"
  allows reviewer "$REPO_ROOT/bin/team-checks agent-team a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"
  allows reviewer "$REPO_ROOT/bin/team-ci-wait https://github.com/me/shop/pull/5"
  if denied settings/reviewer.json "$REPO_ROOT/bin/team-ci-wait https://github.com/me/shop/pull/5"; then return 1; fi
}

@test "the builder's allow rules are the CI wait a worker may run by hand, the CI run of its branch with its reruns and cancels, the check of its own task's tickets, and marking a PR ready" {
  assert_equal "$(jq -r '.permissions.allow[]' "$REPO_ROOT/settings/builder.json")" 'Bash(@TEAM_CODE@/bin/team-ci-wait *)
Bash(@TEAM_CODE@/bin/team-ci-run *)
Bash(@TEAM_CODE@/bin/team-tickets @TASK@ --check)
Bash(gh run rerun *)
Bash(gh-axi run rerun *)
Bash(gh run cancel *)
Bash(gh-axi run cancel *)
Bash(gh pr ready *)
Bash(gh-axi pr ready *)'
  local brief
  # A builder's brief runs the tests its change reaches; the reviewer's run the local checks.
  for brief in builder-ticket delivery/direct-pr delivery/no-mistakes builder-merge-base builder-round; do
    if grep -F -e team-checks -e '{{local_checks}}' "$REPO_ROOT/templates/briefs/$brief.md"; then return 1; fi
    grep -qF '{{tests}}' "$REPO_ROOT/templates/briefs/$brief.md" || [[ $brief == builder-round ]]
  done
  for brief in reviewer rereview verify before-pr/rereview before-pr/verify; do
    grep -qF '`{{team_bin}}/team-checks {{project}} {{head}}`' "$REPO_ROOT/templates/briefs/$brief.md"
  done
  # No template names team-ci-wait, whose rule stays for a worker's wait by hand: a builder's wait
  # on CI comes only through the ci fact's team-ci-run, and the coordinator's checks wait takes the
  # PR's checks after a pass.
  if git -C "${REPO_ROOT:?}" grep -n team-ci-wait -- templates; then return 1; fi
  allows builder "$REPO_ROOT/bin/team-ci-wait https://github.com/me/shop/pull/5"
  allows builder "$REPO_ROOT/bin/team-ci-wait --no-agent-review https://github.com/me/shop/pull/5"
  if allows builder "team-ci-wait https://github.com/me/shop/pull/5"; then return 1; fi
  if allows builder "/elsewhere/bin/team-ci-wait https://github.com/me/shop/pull/5"; then return 1; fi
  if denied settings/builder.json "$REPO_ROOT/bin/team-ci-wait https://github.com/me/shop/pull/5"; then return 1; fi
  # team-ci-run as the brief's ci fact gives it, by the code checkout's full path and no other.
  local sha=a1b2c3d4e5f60718293a4b5c6d7e8f9012345678
  grep -qF '/team-ci-run $project $branch <the full sha you pushed>\`' "$REPO_ROOT/bin/team-brief"
  allows builder "$REPO_ROOT/bin/team-ci-run shop feat/T5-cart--03 $sha"
  if denied settings/builder.json "$REPO_ROOT/bin/team-ci-run shop feat/T5-cart--03 $sha"; then return 1; fi
  if allows builder "team-ci-run shop feat/T5-cart--03 $sha"; then return 1; fi
  if allows builder "/elsewhere/bin/team-ci-run shop feat/T5-cart--03 $sha"; then return 1; fi
  local command
  # The rerun and the cancel an infrastructure failure's line names, as team-ci-wait prints them.
  for command in "gh run rerun 7001 --repo me/shop" "gh run rerun 7001 --job 9001 --repo me/shop" \
    "gh run cancel 7001 --repo me/shop" "gh-axi run rerun 7001 --repo me/shop" "gh-axi run cancel 7001 --repo me/shop"; do
    allows builder "$command" || { echo "the builder may not run: $command" >&2; return 1; }
    if denied settings/builder.json "$command"; then echo "settings/builder.json denies: $command" >&2; return 1; fi
  done
  for command in "gh pr ready https://github.com/me/shop/pull/5" "gh pr ready 5 --repo me/shop" \
    "gh pr ready -R me/shop 5" "gh-axi pr ready 5"; do
    allows builder "$command" || { echo "the builder may not run: $command" >&2; return 1; }
    if denied settings/builder.json "$command"; then echo "settings/builder.json denies: $command" >&2; return 1; fi
  done
  # Turning a PR back into a draft is no builder's step, so the builder's settings deny it.
  for command in "gh pr ready https://github.com/me/shop/pull/5 --undo" "gh pr ready --undo 5" \
    "gh pr ready -R me/shop --undo 5" "gh-axi pr ready 5 --undo"; do
    denied settings/builder.json "$command" || { echo "settings/builder.json allows: $command" >&2; return 1; }
  done
  # The rules are for marking a PR ready and a run's rerun and cancel, and nothing else: no other
  # gh write rides on them, and only team-ci-run starts a workflow's run.
  while IFS= read -r command; do
    if allows builder "$command"; then echo "the builder may run: $command" >&2; return 1; fi
  done <<'COMMANDS'
gh pr merge https://github.com/me/shop/pull/5
gh-axi pr merge 5
gh pr comment https://github.com/me/shop/pull/5 --body-file x.md
gh pr edit 5 --body-file x.md
gh pr review 5 --approve
gh pr close 5
gh-axi pr edit 5 --body-file x.md
gh api repos/me/shop/pulls/5 -X PATCH -f draft=false
gh workflow run ci.yml --repo me/shop --ref feat/T5-cart
gh-axi workflow run ci.yml --repo me/shop --ref feat/T5-cart
gh run delete 7001 --repo me/shop
gh api repos/me/shop/actions/runs/7001/rerun -X POST
COMMANDS
}

@test "the reviewer's allow rules let no raw gh write through, statuses in the command or not" {
  local command
  while IFS= read -r command; do
    if allows reviewer "$command"; then echo "the reviewer may run: $command" >&2; return 1; fi
  done <<'COMMANDS'
gh api repos/me/shop/pulls/5/merge -X PUT -f a=repos/x/statuses/y -f state=success -f context=agent-review -f description=x
gh api repos/me/shop/git/refs/heads/dev -X DELETE -F x=repos/a/statuses/b -f state=success -f context=agent-review -f description=x
gh api repos/me/shop/statuses/a1b2c3d -f state=success -f context=agent-review -f description=x
gh api repos/me/shop/statuses/a1b2c3d -f state=success -f context=ci -f description=x
gh api repos/me/shop/pulls/5/merge -X PUT
gh pr comment https://github.com/me/shop/pull/5 --body-file review.md
gh pr comment https://github.com/me/shop/pull/5 --repo someone/else --body-file review.md
gh pr merge https://github.com/me/shop/pull/5
team-review-status https://github.com/me/shop/pull/5 a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 success x
/elsewhere/bin/team-review-status https://github.com/me/shop/pull/5 a1b2c3d4e5f60718293a4b5c6d7e8f9012345678 success x
COMMANDS
}

@test "GitHub's CI and the macOS Rust job run on every pull request to dev and main, on the merge queue's trial commits and by hand, zizmor's online run on the pull requests and by hand, and no workflow but the comment checker's release and the guide's pages runs on a push, none for a fork's target" {
  local workflow triggers ci=$REPO_ROOT/.github/workflows/ci.yml release=$REPO_ROOT/.github/workflows/comment-check-release.yml
  local pages=$REPO_ROOT/.github/workflows/guide-pages.yml
  # The top-level keys under on:, the branches its pull_request names, and merge_group's types.
  for workflow in ci.yml rust-macos.yml; do
    assert_equal "$(sed -n '/^on:$/,/^[^ ]/s/^  \([a-z_]*\):.*$/\1/p' "$REPO_ROOT/.github/workflows/$workflow")" \
      $'pull_request\nmerge_group\nworkflow_dispatch'
    assert_equal "$(sed -n '/^on:$/,/^[^ ]/s/^    types: //p' "$REPO_ROOT/.github/workflows/$workflow")" "[checks_requested]"
  done
  assert_equal "$(sed -n '/^on:$/,/^[^ ]/s/^  \([a-z_]*\):.*$/\1/p' "$REPO_ROOT/.github/workflows/zizmor-online.yml")" \
    $'pull_request\nworkflow_dispatch'
  for workflow in ci.yml zizmor-online.yml rust-macos.yml; do
    assert_equal "$(sed -n '/^on:$/,/^[^ ]/s/^    branches: //p' "$REPO_ROOT/.github/workflows/$workflow")" "[dev, main]"
  done
  # The data job reads a trial commit's range from the merge group, beside the pull request's.
  run -0 sed -n '/^  data:$/,/^  [a-z]/p' "$ci"
  assert_contains "$output" '${{ github.event.merge_group.base_sha }}'
  assert_contains "$output" '${{ github.event.merge_group.head_sha }}'
  assert_contains "$output" '${{ github.event.pull_request.base.sha }}'
  assert_contains "$output" '${{ github.event.pull_request.head.sha }}'
  # The release runs on a push to dev that reaches what its version is built from, and by hand.
  assert_equal "$(sed -n '/^on:$/,/^[a-z]/{/^ /p}' "$release")" '  push:
    branches: [dev]
    paths: [crates/comment-check/**, Cargo.lock]
  workflow_dispatch:'
  # The guide is served from dev, so its pages are published on a push that changes them.
  assert_equal "$(sed -n '/^on:$/,/^[a-z]/{/^ /p}' "$pages")" '  push:
    branches: [dev]
    paths: [docs/guide/**]
  workflow_dispatch:'
  for workflow in "$REPO_ROOT"/.github/workflows/*.yml; do
    triggers='push|pull_request_target|schedule'
    [[ $workflow != "$release" && $workflow != "$pages" ]] || triggers='pull_request_target|schedule'
    if grep -nE "^\s*($triggers):" "$workflow"; then
      echo "$workflow runs on a push, a schedule or with a fork's target's secrets" >&2
      return 1
    fi
  done
}

@test "the guide's pages workflow publishes docs/guide alone, with no permission at its top, the three a deploy needs on its one job and every action pinned, and cancels no run under way" {
  local file=$REPO_ROOT/.github/workflows/guide-pages.yml checkout
  grep -qxF 'permissions: {}' "$file"
  assert_equal "$(sed -n '/^concurrency:$/,/^[a-z]/s/^  //p' "$file")" $'group: guide-pages\ncancel-in-progress: false'
  assert_equal "$(sed -n '/^jobs:$/,$s/^  \([A-Za-z0-9_-]*\):$/\1/p' "$file")" guide-pages
  assert_equal "$(sed -n '/^    permissions:$/,/^    [a-z]/s/^      //p' "$file")" $'contents: read\npages: write\nid-token: write'
  grep -qx '    runs-on: ubuntu-24.04' "$file"
  # A run by hand on another branch would publish pages no review has seen.
  grep -qxF "    if: github.ref == 'refs/heads/dev'" "$file"
  grep -qx '    environment: github-pages' "$file"
  grep -qx '    timeout-minutes: [0-9]*' "$file"
  # Three actions, each at a full sha with its version, the checkout at CI's pin.
  assert_equal "$(grep -c -E '^ *(- )?uses: ' "$file")" 3
  assert_equal "$(sed -n -E 's/^ *(- )?uses: ([^@]+)@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$/\2/p' "$file")" \
    $'actions/checkout\nactions/upload-pages-artifact\nactions/deploy-pages'
  checkout=$(grep -m1 -o 'actions/checkout@.*' "$REPO_ROOT/.github/workflows/ci.yml")
  grep -qF "uses: $checkout" "$file"
  grep -qx '          persist-credentials: false' "$file"
  assert_equal "$(sed -n 's/^          path: //p' "$file")" docs/guide
}

# The code checkout follows dev, so only a change bound for dev can take a hooked script from a
# running session; a promotion to main follows moves dev already took.
@test "CI's data job holds the hooked scripts to their paths on a change bound for dev, against the base its merge commit or trial commit was built on" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml step
  step=$(sed -n '/^  data:$/,/^  [a-z]/p' "$ci" | sed -n '/^      - name: No hooked script taken from a running session$/,/^      - \|^  [a-z]/p')
  grep -qxF "        if: github.base_ref != 'main' && github.event.merge_group.base_ref != 'refs/heads/main'" <<<"$step"
  grep -qxF '          EVENT: ${{ github.event_name }}' <<<"$step"
  grep -qxF '          QUEUE_BASE_SHA: ${{ github.event.merge_group.base_sha }}' <<<"$step"
  grep -qxF '          base=$QUEUE_BASE_SHA' <<<"$step"
  grep -qxF '          [[ $EVENT != pull_request ]] || base=$(git rev-parse HEAD^1)' <<<"$step"
  grep -qxF '          [[ -n $base ]] || base=$(git merge-base origin/dev HEAD)' <<<"$step"
  grep -qxF '          bin/lib/hook-paths removed . "$base" HEAD' <<<"$step"
}

# What breaks the zizmor rule in the checkout <dir>, one per line: each tracked YAML line whose
# zizmor ignore names no audit or gives no reason after the bracket, as <path>:<line>, and each
# zizmor config file, which would ignore by file or wholesale: zizmor_problems <dir>
zizmor_problems() {
  local config files
  files=$(git -C "${1:?}" ls-files -z -- '*.yml' '*.yaml' | tr '\0' '\n')
  if [[ -n $files ]]; then
    (cd "$1" && xargs -d '\n' grep -H -n -E 'zizmor: *ignore' -- <<<"$files" \
      | grep -v -E ':[0-9]+:.*zizmor: ignore\[[a-z0-9-]+(, *[a-z0-9-]+)*\] +[^ ]' \
      | cut -d: -f1,2 || true)
  fi
  for config in zizmor.yml zizmor.yaml .github/zizmor.yml .github/zizmor.yaml; do
    [[ ! -e $1/$config ]] || echo "$config: a zizmor config"
  done
}

# zizmor's findings are each fixed or ignored on their own line with the audit and its reason.
@test "every zizmor ignore names its audit and its reason, and no zizmor config ignores more" {
  run -0 zizmor_problems "$REPO_ROOT"
  assert_equal "$output" ""
}

# The required offline job and the online run install the same zizmor, so they move together.
@test "zizmor's online run installs the zizmor the required job pins" {
  local key pin
  for key in ZIZMOR_VERSION ZIZMOR_SHA256; do
    pin=$(sed -n "s/^      $key: //p" "$REPO_ROOT/.github/workflows/ci.yml")
    [[ -n $pin ]]
    assert_equal "$(sed -n "s/^      $key: //p" "$REPO_ROOT/.github/workflows/zizmor-online.yml")" "$pin"
  done
}

# The Ubuntu runner's own jq (1.7.1) is older than any machine's, so every Linux job that runs the
# repository's jq programs installs the jq bin/lib/tools.lock takes as its floor, before it runs
# them:
# the release binary by one pin, or, in future-clock, which needs one the clock shim loads into, the
# same version built from its release tarball by that tarball's pin.
@test "every Linux job that runs the bats or toolkit tests installs the jq tools.lock's floor names, by one pin" {
  run -0 ci_jq_problems "$REPO_ROOT/.github/workflows/ci.yml" "$REPO_ROOT/bin/lib/tools.lock"
  assert_equal "$output" "checked test-shards future-clock toolkits"
}

# What breaks the jq rule in the CI workflow <ci>, one per line, then "checked" and the ids of the
# jobs it holds to it: ci_jq_problems <ci> <tools.lock>
ci_jq_problems() {
  local ci=$1 floor id jobs sha='' block runs checked=()
  floor=$(jq -r '.tools[] | select(.name == "jq") | .min' "$2")
  # Each Linux job that names tests/run bats or tests/run toolkits anywhere but in a comment or a
  # line that lists (--list), a run: | block's lines included, by any job id GitHub takes.
  jobs=$(sed -n '/^jobs:$/,$s/^  \([A-Za-z0-9_-]*\):$/\1/p' "$ci")
  for id in $jobs; do
    block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n "/^  $id:\$/,/^  [A-Za-z0-9_-]*:\$/p" | sed '1!{/^  [A-Za-z0-9_-]*:$/d}' | grep -v '^ *#')
    grep -qx '    runs-on: ubuntu-.*' <<<"$block" || continue
    # A job that only lists the files it would run (tests/run bats ... --list) runs none.
    runs=$(grep -v -e '--list' <<<"$block" || true)
    grep -qE 'tests/run (bats|toolkits)' <<<"$runs" || continue
    checked+=("$id")
    [[ $(sed -n 's/^      JQ_VERSION: //p' <<<"$block") == "$floor" ]] || echo "$id: JQ_VERSION is not tools.lock's jq floor $floor"
    # A job that builds jq from its release source (future-clock, for the clock shim) pins the
    # tarball instead of the binary.
    if grep -q '^      JQ_SOURCE_SHA256: ' <<<"$block"; then
      [[ $(sed -n 's/^      JQ_SOURCE_SHA256: //p' <<<"$block") =~ ^[0-9a-f]{64}$ ]] || echo "$id: JQ_SOURCE_SHA256 is no sha256"
    elif [[ -z $sha ]]; then
      sha=$(sed -n 's/^      JQ_SHA256: //p' <<<"$block")
      [[ $sha =~ ^[0-9a-f]{64}$ ]] || echo "$id: JQ_SHA256 is no sha256"
    elif [[ $(sed -n 's/^      JQ_SHA256: //p' <<<"$block") != "$sha" ]]; then
      echo "$id: JQ_SHA256 differs from the first job's"
    fi
    # The install step, its version check, then the tests, in that order; a line that lists runs
    # none.
    grep -xE '      - name: Install jq \$\{\{ env.JQ_VERSION \}\}|      - run: jq --version|.*tests/run (bats|toolkits).*' <<<"$runs" \
      | sed -E 's/.*Install jq.*/install/; s/.*jq --version/version/; s/.*tests\/run.*/tests/' | uniq | tr '\n' ' ' \
      | grep -qx 'install version tests ' || echo "$id: does not install jq and print its version before its tests"
  done
  echo "checked ${checked[*]}"
}

@test "a Linux test job with no jq, a jq off the floor, another sha256 or a source pin that is no sha256 is named, whatever its id and however it runs the tests" {
  local ci=$BATS_TEST_TMPDIR/ci.yml lock=$BATS_TEST_TMPDIR/tools.lock
  echo '{"tools": [{"name": "jq", "min": "1.8.1"}]}' >"$lock"
  cat >"$ci" <<'YAML'
jobs:
  one:
    runs-on: ubuntu-24.04
    env:
      JQ_VERSION: 1.8.1
      JQ_SHA256: 020468de7539ce70ef1bceaf7cde2e8c4f2ca6c3afb84642aabc5c97d9fc2a0d
    steps:
      - run: tests/run bats --changed "$base" --list >"$RUNNER_TEMP/bats.txt"
      - name: Install jq ${{ env.JQ_VERSION }}
      - run: jq --version
      - run: tests/run bats --shard "$SHARD/3"
  two:
    runs-on: ubuntu-24.04
    env:
      JQ_VERSION: 1.7.1
      JQ_SHA256: 1111111111111111111111111111111111111111111111111111111111111111
    steps:
      - run: tests/run toolkits
      - name: Install jq ${{ env.JQ_VERSION }}
      - run: jq --version
  three:
    runs-on: ubuntu-24.04
    steps:
      - run: tests/run shellcheck
  four:
    runs-on: macos-26
    steps:
      - run: tests/run bats --shard "$SHARD/3"
  Five5:
    runs-on: ubuntu-24.04
    steps:
      - run: |
          servers/install
          tests/run toolkits
  six:
    runs-on: ubuntu-24.04
    env:
      JQ_VERSION: 1.8.1
      JQ_SHA256: 020468de7539ce70ef1bceaf7cde2e8c4f2ca6c3afb84642aabc5c97d9fc2a0d
    steps:
      - name: Install jq ${{ env.JQ_VERSION }}
      - run: jq --version
      # tests/run toolkits runs in Five5.
      - run: |
          tests/run bats --shard 1/2
          tests/run bats --shard 2/2
  seven:
    runs-on: ubuntu-24.04
    env:
      JQ_VERSION: 1.8.1
      JQ_SOURCE_SHA256: 2be64e7129cecb11d5906290eba10af694fb9e3e7f9fc208a311dc33ca837eb0
    steps:
      - name: Install jq ${{ env.JQ_VERSION }}
      - run: jq --version
      - run: tests/run bats --clock-ahead 365 --touched "$CLOCK_BASE"
  eight:
    runs-on: ubuntu-24.04
    env:
      JQ_VERSION: 1.8.1
      JQ_SOURCE_SHA256: 2be64e71
    steps:
      - name: Install jq ${{ env.JQ_VERSION }}
      - run: jq --version
      - run: tests/run bats --clock-ahead 365 --touched "$CLOCK_BASE"
YAML
  run -0 ci_jq_problems "$ci" "$lock"
  assert_equal "$output" $'two: JQ_VERSION is not tools.lock\'s jq floor 1.8.1\ntwo: JQ_SHA256 differs from the first job\'s\ntwo: does not install jq and print its version before its tests\nFive5: JQ_VERSION is not tools.lock\'s jq floor 1.8.1\nFive5: JQ_SHA256 differs from the first job\'s\nFive5: does not install jq and print its version before its tests\neight: JQ_SOURCE_SHA256 is no sha256\nchecked one two Five5 six seven eight'
}

@test "a zizmor ignore without an audit or a reason, or a zizmor config, is named" {
  local copy=$BATS_TEST_TMPDIR/copy
  git init -q "$copy"
  mkdir -p "$copy/.github/workflows"
  cat >"$copy/.github/workflows/one.yml" <<'YAML'
    container: archlinux:latest # zizmor: ignore[unpinned-images] a drill run by hand
      - uses: a/b@main # zizmor: ignore[unpinned-uses, ref-confusion] one reason for both
    container: archlinux:latest # zizmor: ignore[unpinned-images]
    container: archlinux:latest # zizmor: ignore[] no audit named
    container: archlinux:latest # zizmor:ignore[unpinned-images] spelled without its space
YAML
  printf '    container: archlinux:latest # zizmor: ignore[unpinned-images]   \n' >>"$copy/.github/workflows/one.yml"
  git -C "${copy:?}" add .github/workflows/one.yml
  run -0 zizmor_problems "$copy"
  assert_equal "$output" $'.github/workflows/one.yml:3\n.github/workflows/one.yml:4\n.github/workflows/one.yml:5\n.github/workflows/one.yml:6'
  git -C "${copy:?}" rm -q --cached .github/workflows/one.yml
  touch "$copy/zizmor.yaml" "$copy/.github/zizmor.yml"
  run -0 zizmor_problems "$copy"
  assert_equal "$output" $'zizmor.yaml: a zizmor config\n.github/zizmor.yml: a zizmor config'
}

# CI and a stranger's fresh clone name no team home, and the checks need none (every test makes
# its own): a malformed command line is the usage error, never the team home's refusal.
@test "tests/run, the team-heavy lock it runs under, and servers/install, which its toolkit tests run, need no team home" {
  unset TEAM_HOME
  run -2 --separate-stderr "$REPO_ROOT/tests/run" nothing
  assert_equal "$stderr" "run: usage: tests/run [shellcheck [--changed [<base>] [--list]]|bats [--shard <k>/<n> [--files <file>] [--list]|--changed [<base>] [--list]|--clock-ahead <days> --touched <base> [--shard <k>/<n>] [--list]]|toolkits [--changed [<base>] [--list]]|rust [--changed [<base>] [--list]|--tests]]"
  run -0 --separate-stderr "$REPO_ROOT/bin/team-heavy" run -- echo ran
  assert_equal "$output" ran
  run -2 --separate-stderr "$REPO_ROOT/servers/install" nothing
  assert_equal "$stderr" "install: usage: servers/install [--force]"
}

# The registry fixture is shaped like the team home's, whose required checks for agent-team are
# the ones dev's protection requires: CI's job ids, each a check name on GitHub, but the jobs
# another job waits for: shard-plan, which plans the shards and builds their programs, the shards
# themselves (test-shards) and future-clock, which test waits for. No job has a name of its own,
# which GitHub would show as the check's in place of the id.
@test "CI's jobs but those another job waits for are exactly agent-team's required checks, and agent-team has no local checks" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  run_bin -0 team project agent-team
  assert_equal "$(ci_needed "$ci")" $'future-clock\nshard-plan\ntest-shards'
  assert_equal "$(jq -c '[.required_checks, .local_checks]' <<<"$output")" \
    "[$(sed -n '/^jobs:$/,$s/^  \([a-z_-]*\):$/\1/p' "$ci" | grep -vxF -f <(ci_needed "$ci") | jq -R . | jq -cs .),[]]"
  if sed '1,/^jobs:$/d' "$ci" | grep -nE '^    name:'; then echo "a job's name replaces its id as its check's" >&2; return 1; fi
}

# One job of ci.yml, its comments left out: ci_job <id>
ci_job() {
  sed -n '/^jobs:$/,$p' "$REPO_ROOT/.github/workflows/ci.yml" |
    sed -n "/^  $1:\$/,/^  [a-z_-]*:\$/p" | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#'
}

# The jobs some job of the workflow <ci> needs, one per line, sorted: ci_needed <ci>
ci_needed() {
  sed -n '/^jobs:$/,$s/^    needs: //p' "$1" | tr -d '[]' | tr ',' '\n' | sed 's/^ *//; s/ *$//' | LC_ALL=C sort -u
}

# A shard job is never a required check itself: the job of the required id waits for every shard,
# for future-clock and for shard-plan, runs even when one failed, and passes only when all did, so a
# failed plan or build, which skips the shards, fails it.
@test "each shard job is needed by the job its name begins with, beside future-clock and shard-plan, which always runs and passes only on their success" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml id shards
  shards=$(sed -n '/^jobs:$/,$s/^  \([a-z_-]*\)-shards:$/\1/p' "$ci")
  assert_equal "$shards" test
  for id in $shards; do
    ci_job "$id-shards" | grep -A1 -x '      matrix:' | grep -qxF '        shard: ${{ fromJSON(needs.shard-plan.outputs.shards) }}' || { echo "$id-shards has no matrix of shard-plan's shards" >&2; return 1; }
    ci_job "$id-shards" | grep -qxF '      SHARDS: ${{ needs.shard-plan.outputs.count }}' || { echo "$id-shards reads no count of shard-plan's" >&2; return 1; }
    ci_job "$id-shards" | grep -qxF '          tests/run bats --shard "$SHARD/$SHARDS" ${PICK_BASE:+--files "$RUNNER_TEMP/timings/selected.txt"}' || { echo "$id-shards runs no shard" >&2; return 1; }
    ci_job "$id" | grep -qx "    needs: \[shard-plan, $id-shards, future-clock\]" || { echo "$id does not need shard-plan, $id-shards and future-clock" >&2; return 1; }
    ci_job "$id" | grep -qx '    if: always()' || { echo "$id does not always run" >&2; return 1; }
    ci_job "$id" | grep -qxF "          RESULT: \${{ needs.$id-shards.result }}" || { echo "$id reads no result of $id-shards" >&2; return 1; }
    ci_job "$id" | grep -qxF "          CLOCK_RESULT: \${{ needs.future-clock.result }}" || { echo "$id reads no result of future-clock" >&2; return 1; }
    ci_job "$id" | grep -qxF "          PLAN_RESULT: \${{ needs.shard-plan.result }}" || { echo "$id reads no result of shard-plan" >&2; return 1; }
    ci_job "$id" | grep -qxF "        run: '[[ \$PLAN_RESULT == success && \$RESULT == success && \$CLOCK_RESULT == success ]]'" || { echo "$id does not pass only on all three's success" >&2; return 1; }
  done
}

# future-clock, which test waits for as for its shards, runs the bats files a change touches a
# year ahead from the base its pull request's merge commit was built on (its first parent, so a PR
# that lags dev runs only its own files), the merge queue's, else the clock-base input or
# origin/dev's merge base, which shard-plan names, refusing any but a full sha before it reaches
# the job's outputs, with the full history the merge base needs, requires its own tests to build
# the shim, and builds the jq the shim loads into. It runs in the shards shard-plan plans for the
# touched files (one for a few light files), each splitting them by shard-plan's timings, under the
# shards' time limit.
@test "future-clock runs the touched bats files a year ahead from the PR merge's, the queue's or the input's base, one shard of them in each shard shard-plan plans for them, and test waits for it" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block plan
  block=$(ci_job future-clock)
  plan=$(ci_job shard-plan)
  grep -qx '    runs-on: ubuntu-.*' <<<"$block"
  assert_equal "$(grep -x '    timeout-minutes: .*' <<<"$block")" "$(ci_job test-shards | grep -x '    timeout-minutes: .*')"
  grep -qxF '    needs: shard-plan' <<<"$block"
  grep -qxF '      fail-fast: false' <<<"$block"
  grep -A1 -x '      matrix:' <<<"$block" | grep -qxF '        shard: ${{ fromJSON(needs.shard-plan.outputs.clock_shards) }}'
  grep -qxF '      SHARD: ${{ matrix.shard }}' <<<"$block"
  grep -qxF '      SHARDS: ${{ needs.shard-plan.outputs.clock_count }}' <<<"$block"
  grep -qxF '      CLOCK_BASE: ${{ needs.shard-plan.outputs.clock_base }}' <<<"$block"
  # It splits by the timings the shards do, so the shards together run each touched file once.
  grep -qxF '          name: timings' <<<"$block"
  grep -qxF '          echo "TESTS_TIMINGS=$RUNNER_TEMP/timings/timings.tsv" >>"$GITHUB_ENV"' <<<"$block"
  (($(grep -nF 'TESTS_TIMINGS=' <<<"$block" | cut -d: -f1) < $(grep -nF 'tests/run bats' <<<"$block" | cut -d: -f1)))
  grep -qxF '          fetch-depth: 0' <<<"$block"
  grep -qxF '      CLOCK_TESTS: require' <<<"$block"
  if grep -nF 'github.event.pull_request.base.sha' <<<"$block"; then echo "future-clock takes the PR's base sha, which lags the merge commit's" >&2; return 1; fi
  # shard-plan names the base, so the job and its count cannot differ in it.
  if grep -nE 'merge-base|HEAD\^1|QUEUE_BASE_SHA|INPUT_BASE' <<<"$block"; then echo "future-clock names its own base" >&2; return 1; fi
  grep -qxF '          fetch-depth: 0' <<<"$plan"
  grep -qxF '          EVENT: ${{ github.event_name }}' <<<"$plan"
  grep -qxF '          QUEUE_BASE_SHA: ${{ github.event.merge_group.base_sha }}' <<<"$plan"
  grep -qxF '          INPUT_BASE: ${{ inputs.clock-base }}' <<<"$plan"
  grep -qxF '          base=${QUEUE_BASE_SHA:-$INPUT_BASE}' <<<"$plan"
  grep -qxF '          [[ $EVENT != pull_request ]] || base=$(git rev-parse HEAD^1)' <<<"$plan"
  grep -qxF '          [[ -n $base ]] || base=$(git merge-base origin/dev HEAD)' <<<"$plan"
  # The base reaches the outputs only as a full sha, so an input with a newline sets none.
  assert_equal "$(grep -A1 -xF '          [[ -n $base ]] || base=$(git merge-base origin/dev HEAD)' <<<"$plan" | tail -n 1)" \
    '          [[ $base =~ ^[0-9a-f]{40}$ ]] || { echo "the base is no full commit or tree sha: $base" >&2; exit 1; }'
  assert_equal "$(grep -c 'GITHUB_OUTPUT' <<<"$plan")" 4
  grep -A2 -xF '          [[ -n $base ]] || base=$(git merge-base origin/dev HEAD)' <<<"$plan" | tail -n 1 | grep -qxF '          echo "base=$base" >>"$GITHUB_OUTPUT"'
  grep -qxF '      clock_base: ${{ steps.base.outputs.base }}' <<<"$plan"
  grep -qxF '      clock_count: ${{ steps.clock.outputs.count }}' <<<"$plan"
  grep -qxF '      clock_shards: ${{ steps.clock.outputs.shards }}' <<<"$plan"
  # Its shards are as many as its touched files need: the list at the base, then the plan of them.
  grep -qxF '          tests/run bats --clock-ahead 365 --touched "$CLOCK_BASE" --list >touched.txt' <<<"$plan"
  grep -qxF '          TESTS_TIMINGS=timings/timings.tsv tests/shards plan "$(nproc)" --files touched.txt >>"$GITHUB_OUTPUT"' <<<"$plan"
  (($(grep -nF 'steps.base.outputs.base' <<<"$plan" | tail -n 1 | cut -d: -f1) < $(grep -nF 'tests/shards plan "$(nproc)" --files' <<<"$plan" | cut -d: -f1)))
  (($(grep -nF 'cp tests/timings.tsv timings/timings.tsv' <<<"$plan" | cut -d: -f1) < $(grep -nF -- '--files touched.txt' <<<"$plan" | cut -d: -f1)))
  grep -qxF '      - run: tests/run bats --clock-ahead 365 --touched "$CLOCK_BASE" --shard "$SHARD/$SHARDS"' <<<"$block"
  # Its jq is built from the release source, Oniguruma's too, each tarball checked by its pin, so
  # the shim loads into it.
  [[ $(sed -n 's/^      JQ_SOURCE_SHA256: //p' <<<"$block") =~ ^[0-9a-f]{64}$ ]]
  [[ $(sed -n 's/^      ONIG_SOURCE_SHA256: //p' <<<"$block") =~ ^[0-9a-f]{64}$ ]]
  grep -qxF '          echo "$JQ_SOURCE_SHA256  $jq" | sha256sum -c -' <<<"$block"
  grep -qxF '          echo "$ONIG_SOURCE_SHA256  $onig" | sha256sum -c -' <<<"$block"
  if grep -n 'jq-linux-amd64' <<<"$block"; then echo "future-clock installs the static jq binary" >&2; return 1; fi
  # clock-base is optional and empty by default. The dispatch's one other input, whole, widens a run
  # to every check and is off by default.
  assert_equal "$(sed -n '/^  workflow_dispatch:$/,/^[^ ]/p' "$ci" | grep -E '^      ([a-z_-]+|  type|  required|  default):')" \
    $'      clock-base:\n        required: false\n        default: ""\n      whole:\n        type: boolean\n        required: false\n        default: false'
}

# Every shard splits by one timings file, which shard-plan writes from the merge queue's latest
# successful CI run through the Actions API, else copies from the checkout, and which it alone may
# read: its token reads the repository and its Actions runs, and no other job's token reads the
# Actions API. The job then compiles the change's own code, so of the steps that run that code
# only the one that reads the timings is given the token, and the checkout leaves none in the
# repository's git config.
@test "test-shards splits by the timings shard-plan reads from the merge queue's latest successful run that landed, and only shard-plan's step that reads them is given a token for the Actions API" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml id ids plan shards step
  plan=$(ci_job shard-plan)
  shards=$(ci_job test-shards)
  # The workflow's token reads the contents alone; shard-plan's reads the Actions runs too.
  assert_equal "$(sed -n '/^permissions:$/,/^[^ ]/p' "$ci" | sed '$d')" $'permissions:\n  contents: read'
  assert_equal "$(sed -n '/^    permissions:$/,/^    [^ ]/p' <<<"$plan" | sed '$d' | sed 's/ *#.*//')" $'    permissions:\n      contents: read\n      actions: read'
  grep -qx '    runs-on: ubuntu-24.04' <<<"$plan"
  grep -qx '    timeout-minutes: 10' <<<"$plan"
  # The token is named once in the job, in the env of the step that reads the timings, and not at
  # all for the whole workflow; no step hands a later one a variable, and no YAML alias repeats it.
  step=$(sed -n "/^      - name: Read the merge queue's latest successful run's timings\$/,/^        run: /p" <<<"$plan")
  grep -qxF '          GH_TOKEN: ${{ github.token }}' <<<"$step"
  assert_equal "$(grep -ciE 'token|secrets|tojson' <<<"$plan")" 1
  if sed '/^jobs:$/,$d' "$ci" | grep -v '^ *#' | grep -niE 'token|secrets'; then echo "the whole workflow is given a token" >&2; return 1; fi
  if grep -nE 'GITHUB_(ENV|PATH)' <<<"$plan"; then echo "a step of shard-plan sets a later step's environment" >&2; return 1; fi
  if grep -v '^ *#' "$ci" | grep -nE '(: |- |<<: *)[&*][A-Za-z]'; then echo "the workflow has a YAML anchor or alias" >&2; return 1; fi
  assert_equal "$(grep -A3 'uses: actions/checkout@' <<<"$plan" | tail -n +2)" $'        with:\n          fetch-depth: 0\n          persist-credentials: false'
  # It writes the timings of the merge queue's latest successful run that landed, else warns and
  # copies the committed file, so it never fails the run, and uploads either as timings.
  grep -qF '::warning::' <<<"$plan"
  grep -qxF '            cp tests/timings.tsv timings/timings.tsv' <<<"$plan"
  grep -qx '      - uses: actions/upload-artifact@[0-9a-f]\{40\} # v[0-9.]*' <<<"$plan"
  grep -qxF '          name: timings' <<<"$plan"
  grep -qxF '          path: timings' <<<"$plan"
  # Every shard waits for it and downloads its timings over tests/timings.tsv before it runs.
  grep -qxF '    needs: shard-plan' <<<"$shards"
  grep -qx '      - uses: actions/download-artifact@[0-9a-f]\{40\} # v[0-9.]*' <<<"$shards"
  grep -qxF '          name: timings' <<<"$shards"
  grep -qxF '          path: ${{ runner.temp }}/timings' <<<"$shards"
  grep -qxF '          echo "TESTS_TIMINGS=$RUNNER_TEMP/timings/timings.tsv" >>"$GITHUB_ENV"' <<<"$shards"
  (($(grep -n 'actions/download-artifact' <<<"$shards" | head -n 1 | cut -d: -f1) < $(grep -nF 'tests/run bats --shard' <<<"$shards" | cut -d: -f1)))
  # How many shards there are, shard-plan plans from the same timings, for the CPUs of its runner,
  # the image the shards run on, and hands on as its outputs.
  grep -qxF '          TESTS_TIMINGS=timings/timings.tsv tests/shards plan "$(nproc)" ${BASE:+--files timings/selected.txt} >>"$GITHUB_OUTPUT"' <<<"$plan"
  (($(grep -nF 'cp tests/timings.tsv timings/timings.tsv' <<<"$plan" | cut -d: -f1) < $(grep -nF 'tests/shards plan "$(nproc)" ${BASE:+' <<<"$plan" | cut -d: -f1)))
  grep -qxF '        id: plan' <<<"$plan"
  grep -qxF '      count: ${{ steps.plan.outputs.count }}' <<<"$plan"
  grep -qxF '      shards: ${{ steps.plan.outputs.shards }}' <<<"$plan"
  assert_equal "$(grep -x '    runs-on: .*' <<<"$plan")" "$(grep -x '    runs-on: .*' <<<"$shards")"
  # The committed tests/timings.tsv stays in place, so tests/repo.bats still checks it.
  if grep -nE 'path: tests$|timings\.tsv +tests/' <<<"$shards"; then echo "test-shards writes over tests/timings.tsv" >&2; return 1; fi
  # A hung gh ends the update before the job's limit, its failure caught like any other, and the
  # artifact outlives GitHub's 30-day window for rerunning a shard.
  grep -qF 'if ! timeout 180 tests/shards update --to timings/timings.tsv 2>update.err; then' <<<"$plan"
  grep -qxF '          retention-days: 30' <<<"$plan"
  grep -qxF '          overwrite: true' <<<"$plan"
  # No other job reads the Actions API: none grants itself a permission or takes the run's token.
  ids=$(sed -n '/^jobs:$/,$s/^  \([a-z_-]*\):$/\1/p' "$ci")
  for id in $ids; do
    [[ $id != shard-plan ]] || continue
    if ci_job "$id" | grep -niE 'permissions:|actions:|token|secrets|tojson|\bgh (run|api|workflow)\b'; then
      echo "$id reads the Actions API or takes a permission" >&2
      return 1
    fi
  done
}

# One named step of a job of ci.yml: ci_step <job> <name>
ci_step() {
  ci_job "$1" | awk -v first="      - name: $2" '/^      - / { on = ($0 == first) } on'
}

# A checkout of a merge commit whose first parent is origin/dev, which is $picked_base, for the
# steps that pick what a run checks: the real tests/ci-base, and a tests/run and a tests/shards that
# log to asked what they were asked, and what a --list finds changed in the checkout. It has the two
# toolkit test files tests/toolkits/a.test.mjs and b.test.mjs, and a tests/lease-spec and a bats
# that log to asked too.
picking_checkout() {
  local tree own
  picking=$BATS_TEST_TMPDIR/picking
  mkdir -p "$picking/checkout/tests/toolkits" "$picking/checkout/tests/vendor/bats-core/bin"
  touch "$picking/checkout/tests/toolkits/a.test.mjs" "$picking/checkout/tests/toolkits/b.test.mjs"
  git init -q -b work "$picking/checkout"
  echo /tests/ >"$picking/checkout/.git/info/exclude"
  tree=$(git -C "${picking:?}/checkout" mktree </dev/null)
  picked_base=$(git -C "${picking:?}/checkout" commit-tree -m base "$tree")
  own=$(git -C "${picking:?}/checkout" commit-tree -p "$picked_base" -m own "$tree")
  git -C "${picking:?}/checkout" update-ref refs/remotes/origin/dev "$picked_base"
  git -C "${picking:?}/checkout" update-ref HEAD \
    "$(git -C "${picking:?}/checkout" commit-tree -p "$picked_base" -p "$own" -m merge "$tree")"
  link_shared ci-base "$REPO_ROOT/tests/ci-base" "$picking/checkout/tests/ci-base"
  shared_make picking-tests-run <<'RUN_STAND_IN'
#!/usr/bin/env bash
echo "$*${TESTS_CHANGED_FILES+, TESTS_CHANGED_FILES=$TESTS_CHANGED_FILES}" >>"$ASKED"
[[ $* == *--list ]] || exit 0
git status --porcelain --untracked-files=all >>"$ASKED"
[[ $1 != bats ]] || STAND_IN_LIST=${STAND_IN_BATS_LIST-$STAND_IN_LIST}
printf '%s' "$STAND_IN_LIST"
exit "$STAND_IN_EXIT"
RUN_STAND_IN
  ln -f "$BATS_RUN_TMPDIR/shared/picking-tests-run" "$picking/checkout/tests/run"
  shared_make picking-tests-shards <<'SHARDS_STAND_IN'
#!/usr/bin/env bash
echo "shards $1 ${*:3}" | sed 's/ $//' >>"$ASKED"
SHARDS_STAND_IN
  ln -f "$BATS_RUN_TMPDIR/shared/picking-tests-shards" "$picking/checkout/tests/shards"
  shared_make picking-tests-lease-spec <<'LEASE_STAND_IN'
#!/usr/bin/env bash
echo "lease-spec${*:+ $*}" >>"$ASKED"
[[ $* != *--list ]] || printf '%s' "$STAND_IN_LEASE_LIST"
LEASE_STAND_IN
  ln -f "$BATS_RUN_TMPDIR/shared/picking-tests-lease-spec" "$picking/checkout/tests/lease-spec"
  shared_make picking-bats <<'BATS_STAND_IN'
#!/usr/bin/env bash
echo "one file: $*" >>"$ASKED"
BATS_STAND_IN
  ln -f "$BATS_RUN_TMPDIR/shared/picking-bats" "$picking/checkout/tests/vendor/bats-core/bin/bats"
}

# Start a run's jobs afresh in that checkout, with what a --list prints and exits with:
# picking_run <list> <exit>
picking_run() {
  rm -rf "${picking:?}/temp" "${picking:?}/checkout/timings"
  mkdir "$picking/temp"
  : >"$picking/asked"
  : >"$picking/output"
  : >"$picking/env"
  picking_env=(STAND_IN_LIST="$1" STAND_IN_EXIT="$2" ASKED="$picking/asked"
    GITHUB_OUTPUT="$picking/output" GITHUB_ENV="$picking/env" RUNNER_TEMP="$picking/temp")
}

# Run one step's script as GitHub runs a run: step, with these variables too:
# picking_step <job> <name> [<name>=<value>]...
picking_step() {
  ci_step "$1" "$2" >"$picking/step.yml"
  run_block <"$picking/step.yml" >"$picking/step.sh"
  sed -n 's/^        run: \([^|]\)/\1/p' "$picking/step.yml" >>"$picking/step.sh"
  [[ -s $picking/step.sh ]] || { echo "$1 has no run: step named $2" >&2; return 1; }
  run env -u GITHUB_EVENT_NAME -u GITHUB_BASE_REF -u WHOLE -u TESTS_CHANGED_FILES \
    "${picking_env[@]}" "${@:3}" bash -c 'cd "$1" && bash -e ../step.sh' _ "$picking/checkout"
}

# picking_step where the step's if: holds, as GitHub reads it: with what the pick step handed on,
# and what the steps before wrote to GITHUB_ENV, which the script gets too. An if: with anything but
# those, the event's name and strings, compared and joined, fails the case.
picking_step_if() {
  local condition answer met=0 handed=()
  mapfile -t handed <"$picking/env"
  condition=$(ci_step "$1" "$2" | sed -n 's/^        if: //p' | sed -E "s/github\.event_name/\$GITHUB_EVENT_NAME/g
    s/env\.([A-Z_]+)/\${\1:-}/g; s/steps\.pick\.outputs\.([a-z]+)/\${pick_\1:-}/g")
  if [[ -n $condition ]]; then
    mapfile -t -O "${#handed[@]}" handed < <(sed 's/^/pick_/' "$picking/output")
    answer=$(env "${handed[@]}" "${@:3}" bash -uc "[[ $condition ]]" 2>&1) || met=$?
    [[ $met -le 1 && -z $answer ]] || { echo "the if: of $2 cannot be read here: $answer" >&2; return 1; }
    # A step GitHub skips fails nothing.
    ((met == 0)) || { run true; return 0; }
  fi
  picking_step "$1" "$2" "${handed[@]}" "${@:3}"
}

# Which bats files the shards run and which scripts shellcheck reads: those the change reaches on a
# pull request to dev and on a builder's branch, and every one where a change lands or is released,
# and by hand when asked. The steps' own scripts run here, over a stand-in tests/run, with what each
# event gives them.
@test "CI runs the bats files and checks the scripts a change reaches on a pull request to dev and on a branch, and every one on a trial commit, a pull request to main and by hand with whole" {
  local label event ref whole queue base picked asked plan shards pick
  picking_checkout
  while IFS='|' read -r label event ref whole queue base asked; do
    picking_run $'tests/a.bats\ntests/b.bats\n' 0
    picking_step shard-plan 'Pick the bats files the change reaches' GITHUB_EVENT_NAME="$event" \
      GITHUB_BASE_REF="$ref" WHOLE="$whole" QUEUE_BASE_SHA="$queue"
    assert_equal "$label: $status" "$label: 0"
    picked=$(sed -n 's/^base=//p' "$picking/output")
    assert_equal "$label: ${picked/$picked_base/dev}" "$label: $base"
    if [[ -n $base ]]; then
      assert_contains "$output" "2 bats files"
      assert_contains "$output" $'tests/a.bats\ntests/b.bats'
    fi
    picking_step shard-plan 'Plan the shards' BASE="$picked"
    assert_equal "$label: $status" "$label: 0"
    # The shard reads the artifact's copy of what the plan's job wrote.
    mv "$picking/checkout/timings" "$picking/temp/timings"
    picking_step test-shards "Run the shard's bats files" GITHUB_EVENT_NAME="$event" \
      PICK_BASE="$picked" SHARD=2 SHARDS=3
    assert_equal "$label: $status" "$label: 0"
    picking_step shellcheck 'Check the shell scripts' GITHUB_EVENT_NAME="$event" \
      GITHUB_BASE_REF="$ref" WHOLE="$whole"
    assert_equal "$label: $status" "$label: 0"
    assert_equal "$label: $(sed "s/$picked_base/dev/g; s|$picking/temp|temp|g" "$picking/asked" | paste -sd';')" \
      "$label: $asked"
    # Whatever list there is, the artifact has it.
    case $event:$base in
      *:dev) assert_equal "$(<"$picking/temp/timings/selected.txt")" $'tests/a.bats\ntests/b.bats' ;;
      merge_group:) assert_equal "$(ls "$picking/temp/timings")" changed.txt ;;
      *) assert_equal "$(ls "$picking/temp/timings")" '' ;;
    esac
  done <<'CASES'
a pull request to dev|pull_request|dev|||dev|bats --changed dev --list;shards plan --files timings/selected.txt;bats --shard 2/3 --files temp/timings/selected.txt;shellcheck --changed dev
a builder's branch|workflow_dispatch||false||dev|bats --changed dev --list;shards plan --files timings/selected.txt;bats --shard 2/3 --files temp/timings/selected.txt;shellcheck --changed dev
a trial commit|merge_group|||bbb222||bats --changed bbb222 --list;shards plan;bats --shard 2/3, TESTS_CHANGED_FILES=temp/timings/changed.txt;shellcheck
a pull request to main|pull_request|main||||shards plan;bats --shard 2/3;shellcheck
by hand with whole|workflow_dispatch||true|||shards plan;bats --shard 2/3;shellcheck
CASES
  # What GitHub gives those steps: the inputs, the queue's base, and one base from the plan to
  # every shard, so no shard reads a base of its own.
  plan=$(ci_job shard-plan) shards=$(ci_job test-shards)
  pick=$(ci_step shard-plan 'Pick the bats files the change reaches')
  grep -qxF '        id: pick' <<<"$pick"
  grep -qxF '          WHOLE: ${{ inputs.whole }}' <<<"$pick"
  grep -qxF '          QUEUE_BASE_SHA: ${{ github.event.merge_group.base_sha }}' <<<"$pick"
  ci_step shard-plan 'Plan the shards' | grep -qxF '          BASE: ${{ steps.pick.outputs.base }}'
  grep -qxF '      base: ${{ steps.pick.outputs.base }}' <<<"$plan"
  ci_step test-shards "Run the shard's bats files" | grep -qxF '          PICK_BASE: ${{ needs.shard-plan.outputs.base }}'
  if grep -n 'ci-base' <<<"$shards"; then echo "a shard names a base of its own" >&2; return 1; fi
  ci_step shellcheck 'Check the shell scripts' | grep -qxF '          WHOLE: ${{ inputs.whole }}'
  assert_equal "$(ci_job shellcheck | grep -A3 'uses: actions/checkout@' | tail -n +2)" \
    $'        with:\n          fetch-depth: 0\n          persist-credentials: false'
  # The list is made first, before a step writes a file that --changed would read as the change's.
  assert_equal "$(grep '^      - ' <<<"$plan" | sed -n 2p)" '      - name: Pick the bats files the change reaches'
  # Only the shards and the toolkits job hand a run the list of what --changed would run.
  assert_equal "$(grep -v '^ *#' "$REPO_ROOT/.github/workflows/ci.yml" | grep -c TESTS_CHANGED_FILES)" 2
  assert_equal "$(ci_job test-shards | grep -c TESTS_CHANGED_FILES):$(ci_job toolkits | grep -c TESTS_CHANGED_FILES)" 1:1
}

@test "CI's shard-plan fails when it cannot make the list the shards run, and only warns when a trial commit's count of what --changed would miss has none" {
  local step='Pick the bats files the change reaches'
  picking_checkout
  # A list cut short with a base: no base is handed on, and the job fails.
  picking_run $'tests/a.bats\n' 1
  picking_step shard-plan "$step" GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev QUEUE_BASE_SHA=
  assert_equal "$status:$(<"$picking/output")" 1:
  # On a trial commit the list only counts, so the run goes on, with no list cut short.
  picking_run $'tests/a.bats\n' 1
  picking_step shard-plan "$step" GITHUB_EVENT_NAME=merge_group QUEUE_BASE_SHA=bbb222
  assert_equal "$status:$(<"$picking/output")" 0:base=
  assert_contains "$output" '::warning'
  assert_equal "$(ls "$picking/checkout/timings")" ''
  # A change that reaches no bats file hands on an empty list, never a blank line.
  picking_run '' 0
  picking_step shard-plan "$step" GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev QUEUE_BASE_SHA=
  assert_equal "$status:$(<"$picking/output")" "0:base=$picked_base"
  assert_contains "$output" '0 bats files'
  assert_equal "$(wc -c <"$picking/checkout/timings/selected.txt")" 0
  # A base that cannot be read, here with no origin/dev, is no reason to run less or more.
  picking_run '' 0
  git -C "${picking:?}/checkout" update-ref -d refs/remotes/origin/dev
  picking_step shard-plan "$step" GITHUB_EVENT_NAME=workflow_dispatch QUEUE_BASE_SHA=
  assert_equal "$status:$(<"$picking/output"):$(<"$picking/asked")" 1::
}

# The toolkits job runs the toolkit tests the change can affect on a pull request to dev and on a
# builder's branch, and every one where a change lands or is released, and by hand when asked. The
# code follow's file, which needs the real cargo that only this job gives it, runs with every
# toolkit test and where --changed picks it. Its set-up, but for the two steps that save a cache,
# and its two browser steps run always.
@test "CI's toolkits job runs the toolkit tests a change can affect on a pull request to dev and on a branch, every one on a trial commit, a pull request to main and by hand with whole, and the code follow with them or when picked" {
  local label event ref whole queue list bats_list base asked picked job step
  # shellcheck disable=SC2034 # the cases name these four lists, read as ${!list} and ${!bats_list}
  local all=$'tests/toolkits/a.test.mjs\ntests/toolkits/b.test.mjs\n' some=$'tests/toolkits/b.test.mjs\n'
  # shellcheck disable=SC2034 # as above
  local picked_follow=$'tests/a.bats\ntests/code-follow-cargo.bats\n' other=$'tests/code-follow-cargo.bats.md\n'
  picking_checkout
  while IFS='|' read -r label event ref whole queue list bats_list base asked; do
    picking_run "${!list}" 0
    picking_step toolkits 'Pick the toolkit tests the change can affect' GITHUB_EVENT_NAME="$event" \
      GITHUB_BASE_REF="$ref" WHOLE="$whole" QUEUE_BASE_SHA="$queue" STAND_IN_BATS_LIST="${!bats_list}"
    assert_equal "$label: $status" "$label: 0"
    picked=$(sed -n 's/^base=//p' "$picking/output")
    assert_equal "$label: ${picked/$picked_base/dev}" "$label: $base"
    [[ -z $base ]] || assert_contains "$output" "$(grep -c . <<<"${!list%$'\n'}") of 2 toolkit test files"
    picking_step_if toolkits 'Run the toolkit tests' GITHUB_EVENT_NAME="$event" PICK_BASE="$picked"
    assert_equal "$label: $status" "$label: 0"
    picking_step_if toolkits 'Follow the code checkout with the real cargo' GITHUB_EVENT_NAME="$event"
    assert_equal "$label: $status" "$label: 0"
    assert_equal "$label: $(sed "s/$picked_base/dev/g; s|$picking/temp|temp|g" "$picking/asked" | paste -sd';')" \
      "$label: $asked"
  done <<'CASES'
a pull request to dev that changes no toolkit|pull_request|dev|||some|other|dev|toolkits --changed dev --list;bats --changed dev --list;toolkits --changed dev
a pull request to dev that changes a toolkit|pull_request|dev|||all|other|dev|toolkits --changed dev --list;bats --changed dev --list;toolkits --changed dev;one file: tests/code-follow-cargo.bats
a pull request to dev that reaches the code follow|pull_request|dev|||some|picked_follow|dev|toolkits --changed dev --list;bats --changed dev --list;toolkits --changed dev;one file: tests/code-follow-cargo.bats
a builder's branch|workflow_dispatch||false||some|other|dev|toolkits --changed dev --list;bats --changed dev --list;toolkits --changed dev
a trial commit|merge_group|||bbb222|some|other||toolkits --changed bbb222 --list;toolkits, TESTS_CHANGED_FILES=temp/changed-toolkits.txt;one file: tests/code-follow-cargo.bats
a pull request to main|pull_request|main|||some|other||toolkits;one file: tests/code-follow-cargo.bats
by hand with whole|workflow_dispatch||true||some|other||toolkits;one file: tests/code-follow-cargo.bats
CASES
  # What GitHub gives those steps, over the whole history, which the base needs.
  job=$(ci_job toolkits)
  step=$(ci_step toolkits 'Pick the toolkit tests the change can affect')
  grep -qxF '        id: pick' <<<"$step"
  grep -qxF '          WHOLE: ${{ inputs.whole }}' <<<"$step"
  grep -qxF '          QUEUE_BASE_SHA: ${{ github.event.merge_group.base_sha }}' <<<"$step"
  ci_step toolkits 'Run the toolkit tests' | grep -qxF '          PICK_BASE: ${{ steps.pick.outputs.base }}'
  assert_equal "$(grep -A3 'uses: actions/checkout@' <<<"$job" | tail -n +2)" \
    $'        with:\n          fetch-depth: 0\n          persist-credentials: false'
  # The pick comes first, before a step writes a file that --changed would read as the change's, and
  # no later step writes jq there either, since the tests' own --changed reads the checkout again.
  assert_equal "$(grep '^      - ' <<<"$job" | sed -n 2p)" '      - name: Pick the toolkit tests the change can affect'
  if grep -nE '(mkdir|-o) "?jq-bin|\$PWD/jq-bin' <<<"$job"; then echo "the toolkits job writes jq in its checkout" >&2; return 1; fi
  # Every other step runs on every event, but the caches' saves, which a trial commit skips.
  assert_equal "$(awk '/^      - /{ step = $0 } /^        if: /{ print step }' <<<"$job")" \
    "      - name: Save Playwright's pinned browsers
      - name: Save the browsers' system libraries' packages
      - name: Follow the code checkout with the real cargo"
}

@test "CI's toolkits job fails when it cannot make the lists its picks need, and only warns when a trial commit's count of what --changed would miss has none" {
  local step='Pick the toolkit tests the change can affect'
  picking_checkout
  # A list cut short with a base: no pick is handed on, and the job fails.
  picking_run $'tests/toolkits/a.test.mjs\n' 1
  picking_step toolkits "$step" GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev QUEUE_BASE_SHA=
  assert_equal "$status:$(<"$picking/output")" 1:
  # On a trial commit the list only counts, so every test runs, with no list cut short.
  picking_run $'tests/toolkits/a.test.mjs\n' 1
  picking_step toolkits "$step" GITHUB_EVENT_NAME=merge_group QUEUE_BASE_SHA=bbb222
  assert_equal "$status:$(sed -n 's/^base=//p' "$picking/output")" 0:
  assert_contains "$output" '::warning'
  assert_equal "$(ls "$picking/temp")" ''
  picking_step_if toolkits 'Run the toolkit tests' GITHUB_EVENT_NAME=merge_group PICK_BASE=
  assert_equal "$status:$(tail -n 1 "$picking/asked")" \
    "0:toolkits, TESTS_CHANGED_FILES=$picking/temp/changed-toolkits.txt"
  # A base that cannot be read, here with no origin/dev, is no reason to run less or more.
  picking_run '' 0
  git -C "${picking:?}/checkout" update-ref -d refs/remotes/origin/dev
  picking_step toolkits "$step" GITHUB_EVENT_NAME=workflow_dispatch QUEUE_BASE_SHA=
  assert_equal "$status:$(<"$picking/output"):$(<"$picking/asked")" 1::
}

# The teamd, team and door-discord that the shards and future-clock run are built once per run, by
# shard-plan on the pinned toolchain once its plan is made, and handed to each of them as an
# artifact they download, make executable and name by TEAM_TEAMD, TEAM_CLI and TEAM_DOOR_DISCORD
# before they run bats, so tests/helpers/common.bash builds nothing in them.
@test "shard-plan ends by building teamd, team and door-discord once for the shards and future-clock, which run them as TEAM_TEAMD, TEAM_CLI and TEAM_DOOR_DISCORD" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block id job runs
  # The steps after the timings' upload, the last of the plan's own.
  block=$(ci_job shard-plan | sed '1,/^          retention-days: 30$/d')
  grep -qxF '          rustup toolchain install' <<<"$block"
  grep -qxF '      - run: cargo build --release --locked --bin teamd --bin team --bin door-discord' <<<"$block"
  grep -qx '      - uses: actions/upload-artifact@[0-9a-f]\{40\} # v[0-9.]*' <<<"$block"
  grep -qxF '          name: teamd' <<<"$block"
  grep -A3 -xF '          path: |' <<<"$block" | tail -n 3 \
    | diff - <(printf '            target/release/teamd\n            target/release/team\n            target/release/door-discord\n')
  grep -qxF '          if-no-files-found: error' <<<"$block"
  grep -qxF '          retention-days: 1' <<<"$block"
  # Every job that runs tests/run bats needs it, puts its binaries in the checkout's
  # target/release/, where teamd service ensure finds them, and names them before the bats run.
  while read -r id; do
    job=$(ci_job "$id")
    # A job that only lists the files it would run (--list) runs none.
    runs=$(grep -v -e '--list' <<<"$job" || true)
    grep -q 'tests/run bats' <<<"$runs" || continue
    grep -qxE '    needs: (shard-plan|\[.*\bshard-plan\b.*\])' <<<"$job" || { echo "$id runs bats without needing shard-plan" >&2; return 1; }
    grep -qxF '          name: teamd' <<<"$job" || { echo "$id downloads no teamd" >&2; return 1; }
    grep -qxF '          path: target/release' <<<"$job"
    grep -qxF '          chmod +x target/release/teamd target/release/team target/release/door-discord' <<<"$job"
    grep -qxF '          echo "TEAM_TEAMD=$PWD/target/release/teamd" >>"$GITHUB_ENV"' <<<"$job"
    grep -qxF '          echo "TEAM_CLI=$PWD/target/release/team" >>"$GITHUB_ENV"' <<<"$job"
    grep -qxF '          echo "TEAM_DOOR_DISCORD=$PWD/target/release/door-discord" >>"$GITHUB_ENV"' <<<"$job"
    (($(grep -nF 'TEAM_TEAMD=' <<<"$job" | cut -d: -f1) < $(grep -nF 'tests/run bats' <<<"$job" | cut -d: -f1)))
    (($(grep -nF 'TEAM_CLI=' <<<"$job" | cut -d: -f1) < $(grep -nF 'tests/run bats' <<<"$job" | cut -d: -f1)))
    (($(grep -nF 'TEAM_DOOR_DISCORD=' <<<"$job" | cut -d: -f1) < $(grep -nF 'tests/run bats' <<<"$job" | cut -d: -f1)))
  done < <(sed -n '/^jobs:$/,$s/^  \([a-z_-]*\):$/\1/p' "$ci")
}

# A newer run cancels an older one of the same workflow, event and ref (a pull request's runs, by
# its refs/pull/<n>/merge, or a branch's dispatched ones), only for a pull request or a dispatch,
# never a merge queue's trial commit or a run of another event, since team-ci-run waits on a
# dispatched run or the PR's.
@test "CI, zizmor's online run and the macOS Rust job cancel an older run of the same event and ref, only a pull request's or a dispatch's" {
  local workflow
  for workflow in ci.yml zizmor-online.yml rust-macos.yml; do
    assert_equal "$(sed -n '/^concurrency:$/,/^[^ ]/p' "$REPO_ROOT/.github/workflows/$workflow" | sed '$d')" \
      "concurrency:
  group: \${{ github.workflow }}-\${{ github.event_name }}-\${{ github.ref }}
  cancel-in-progress: \${{ github.event_name == 'pull_request' || github.event_name == 'workflow_dispatch' }}"
  done
}

# A curl written in a workflow file retries a transient failure, as a release download's HTTP 504
# failed the required zizmor job twice on one head.
@test "every curl in a workflow retries a transient failure" {
  local workflow line found=0
  for workflow in "$REPO_ROOT"/.github/workflows/*.yml; do
    while IFS= read -r line; do
      found=$((found + 1))
      [[ $line == *'curl --retry 5 --retry-all-errors '* ]] || { echo "${workflow##*/}: $line" >&2; return 1; }
    done < <(grep -v '^ *#' "$workflow" | grep -E '(^|[^a-z])curl ')
  done
  ((found >= 5))
}

# The toolkit tests run MongoDB's Database Tools, which CI installs by the lock's own command, so
# the pins live in tools.lock alone. It installs no other download tool, which no toolkit test
# runs and whose failed download would fail the job.
@test "CI's toolkits job installs tools.lock's Database Tools, and no other download tool, by tools.jq's command, into ~/.local/bin on PATH, before the toolkit tests" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block tool install
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  toolkits:$/,/^  [a-z_-]*:$/p' | sed '$d')
  grep -qxF '          for tool in mongodump mongorestore mongoimport; do' <<<"$block"
  grep -qxF "            fix=\$(jq -L bin/lib -r --arg os arch --arg machine x86_64 --arg tool \"\$tool\" 'include \"tools\"; download_install(\$tool; \$os; \$machine)' bin/lib/tools.lock)" <<<"$block"
  grep -qxF '            [[ -n $fix ]]' <<<"$block"
  grep -qxF '            bash -c "$fix"' <<<"$block"
  grep -qxF '          echo "$HOME/.local/bin" >>"$GITHUB_PATH"' <<<"$block"
  (($(grep -n 'download_install' <<<"$block" | cut -d: -f1) < $(grep -nxF '      - name: Run the toolkit tests' <<<"$block" | cut -d: -f1)))
  # The loop is the job's only install from the lock's download entries.
  assert_equal "$(grep -c 'download_' <<<"$block")" 1
  for tool in mongodump mongorestore mongoimport; do
    install=$(jq -L "$REPO_ROOT/bin/lib" -r --arg os arch --arg machine x86_64 --arg tool "$tool" 'include "tools"; download_install($tool; $os; $machine)' "$REPO_ROOT/bin/lib/tools.lock")
    [[ $install == 'f=$(mktemp) && d=$(mktemp -d) && curl --retry 5 --retry-all-errors --speed-limit 1 --speed-time 60 '*"/.local/bin/$tool "* ]] || { echo "tools.lock has no command for $tool: $install" >&2; return 1; }
  done
}

# CI lints with the lock's shellcheck, installed by the lock's own command, so no workflow states a
# version of its own.
@test "CI's shellcheck job installs tools.lock's shellcheck by tools.jq's command, on PATH before tests/run shellcheck" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block install
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  shellcheck:$/,/^  [a-z_-]*:$/p' | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#')
  grep -qxF "          fix=\$(jq -L bin/lib -r --arg os arch --arg machine x86_64 'include \"tools\"; download_install(\"shellcheck\"; \$os; \$machine)' bin/lib/tools.lock)" <<<"$block"
  grep -qxF '          [[ -n $fix ]]' <<<"$block"
  grep -qxF '          bash -c "$fix"' <<<"$block"
  grep -qxF '          echo "$HOME/.local/bin" >>"$GITHUB_PATH"' <<<"$block"
  (($(grep -n 'download_install' <<<"$block" | cut -d: -f1) < $(grep -nxF '          tests/run shellcheck ${base:+--changed "$base"}' <<<"$block" | cut -d: -f1)))
  install=$(jq -L "$REPO_ROOT/bin/lib" -r --arg os arch --arg machine x86_64 'include "tools"; download_install("shellcheck"; $os; $machine)' "$REPO_ROOT/bin/lib/tools.lock")
  [[ $install == *' curl '*'/shellcheck/releases/download/'*'.local/bin/shellcheck'* ]] || { echo "tools.lock has no command for shellcheck: $install" >&2; return 1; }
  if grep -nE 'SHELLCHECK_|shellcheck-v[0-9]' "$ci"; then echo "ci.yml holds a second copy of the pin" >&2; return 1; fi
}

# The toolkits job installs Playwright's system libraries by tests/playwright-deps, which limits
# each of its fetches, between the restore and the save of two caches: the browsers by
# playwright-core's version, the libraries' packages by that and the runner image's, else the latest
# of the same playwright-core. A trial commit saves neither, since no other run reads its ref's.
@test "CI's toolkits job restores Playwright's browsers and its libraries' packages, installs by tests/playwright-deps and saves both but on a trial commit" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block cache path
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  toolkits:$/,/^  [a-z_-]*:$/p' | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#')
  grep -qxF '          sudo -n -H env "PATH=$PATH" tests/playwright-deps "$HOME/.cache/playwright-debs"' <<<"$block"
  grep -qxF '          node servers/node_modules/playwright-core/cli.js install chromium firefox webkit' <<<"$block"
  if grep -nF -- '--with-deps' <<<"$block"; then echo "the toolkits job installs the libraries with no limit" >&2; return 1; fi
  grep -qxF '          key=$ImageOS-$RUNNER_ARCH-$version' <<<"$block"
  grep -qxF '          echo "browsers=playwright-browsers-$key" >>"$GITHUB_OUTPUT"' <<<"$block"
  grep -qxF '          echo "debs=playwright-debs-$key-$ImageVersion" >>"$GITHUB_OUTPUT"' <<<"$block"
  grep -qxF '          echo "debs-prefix=playwright-debs-$key-" >>"$GITHUB_OUTPUT"' <<<"$block"
  grep -qxF '          restore-keys: ${{ steps.playwright.outputs.debs-prefix }}' <<<"$block"
  # Each cache is restored and saved at one path and key, and saved only on a miss of that key.
  for cache in browsers:ms-playwright debs:playwright-debs; do
    path=${cache#*:} cache=${cache%:*}
    assert_equal "$(grep -cxF "          path: ~/.cache/$path" <<<"$block")" 2
    assert_equal "$(grep -cxF "          key: \${{ steps.playwright.outputs.$cache }}" <<<"$block")" 2
    grep -qxF "        if: steps.$cache.outputs.cache-hit != 'true' && github.event_name != 'merge_group'" <<<"$block"
  done
  assert_equal "$(grep -oE 'uses: actions/cache[a-z/]*' <<<"$block" | cut -d' ' -f2)" \
    $'actions/cache/restore\nactions/cache/restore\nactions/cache/save\nactions/cache/save'
  # Restored before the install, saved after it and before the tests.
  assert_equal "$(grep -oE 'actions/cache/[a-z]+|tests/playwright-deps|name: Run the toolkit tests' <<<"$block" | uniq)" \
    $'actions/cache/restore\ntests/playwright-deps\nactions/cache/save\nname: Run the toolkit tests'
}

# A narrower include, or an exclude, turns the comment checker off for the files left out with every
# other check green, check --base never reading a config. Held to its exact text, so loosening it
# shows as a changed test. The [width] table is the paths its width command holds: all of bin/ and
# tests/ but their vendored and fixture directories.
@test "comment-check.toml has the comment checker read all of crates/ and its width command all of bin/ and tests/ but their vendored and fixture directories" {
  assert_equal "$(cat "$REPO_ROOT/comment-check.toml")" \
    $'include = ["crates/"]\n\n[width]\ninclude = ["bin/", "tests/"]\nexclude = ["bin/lib/vendor/", "tests/vendor/", "tests/fixtures/"]'
}

# Hold that a Rust job, <block> of <workflow>, installs comment-check before tests/run rust by
# tools.lock's own command for its runner, into the directory the lock names, which the step puts on
# PATH, so the workflow holds no second copy of the pin:
# installs_comment_check <workflow> <block> <os> <machine>
installs_comment_check() {
  local file=$1 block=$2 os=$3 machine=$4
  grep -qxF "          fix=\$(jq -L bin/lib -r --arg os $os --arg machine $machine 'include \"tools\"; release_install(\"comment-check\"; \$os; \$machine)' bin/lib/tools.lock)" <<<"$block"
  grep -qxF '          [[ -n $fix ]]' <<<"$block"
  grep -qxF '          bash -c "$fix"' <<<"$block"
  grep -qxF '          echo "$HOME/.local/bin" >>"$GITHUB_PATH"' <<<"$block"
  (($(grep -n 'release_install' <<<"$block" | cut -d: -f1) < $(grep -n 'run: tests/run rust' <<<"$block" | head -n 1 | cut -d: -f1)))
  # shellcheck disable=SC2088 # the lock's own text, never expanded
  assert_equal "$(jq -r --arg os "$os" '.tools[] | select(.name == "comment-check") | .dir[$os]' "$REPO_ROOT/bin/lib/tools.lock")" '~/.local/bin'
  local install
  install=$(jq -L "$REPO_ROOT/bin/lib" -r --arg os "$os" --arg machine "$machine" \
    'include "tools"; release_install("comment-check"; $os; $machine)' "$REPO_ROOT/bin/lib/tools.lock")
  [[ $install == 'f=$(mktemp) && curl --retry 5 --retry-all-errors --speed-limit 1 --speed-time 60 -fsSLo "$f" https://'* ]] || { echo "tools.lock has no command for $os $machine: $install" >&2; return 1; }
  if grep -nE 'comment-check-v[0-9]|comment-check.*[0-9a-f]{64}' "$file"; then echo "$file holds a second copy of the pin" >&2; return 1; fi
}

# The rust job checks the Cargo workspace on Linux: where it has a base (on a pull request to dev
# and a builder's branch tests/ci-base's, on a merge queue's trial commit the queue's) only what
# reaches a Rust path since it, so it reports on every PR and skips that check on any other, and
# with none the whole workspace; its cargo-nextest and cargo-deny are tools.lock's pins, each
# archive checked by the lock's SHA-256, and its comment-check is installed by the lock's own
# command.
@test "CI's rust job runs tests/run rust on what a change reaches since its base, whole with none, with tools.lock's cargo-nextest, cargo-deny and comment-check and the pinned toolchain" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block tool key version sha source
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  rust:$/,/^  [a-z_-]*:$/p' | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#')
  [[ -n $block ]] || { echo "ci.yml has no rust job" >&2; return 1; }
  grep -qx '    runs-on: ubuntu-24.04' <<<"$block"
  grep -qx '    timeout-minutes: 40' <<<"$block"
  # The checkout has the whole history, for the base, and keeps no credential.
  grep -qx '      - uses: actions/checkout@[0-9a-f]\{40\} # v[0-9.]*' <<<"$block"
  grep -qxF '          fetch-depth: 0' <<<"$block"
  grep -qxF '          persist-credentials: false' <<<"$block"
  # Each tool by its lock pin and the SHA-256 the lock checks its Linux archive by.
  for tool in cargo-nextest cargo-deny; do
    key=$(tr a-z- A-Z_ <<<"$tool")
    version=$(sed -n "s/^      ${key}_VERSION: //p" <<<"$block")
    sha=$(sed -n "s/^      ${key}_SHA256: //p" <<<"$block")
    assert_equal "$tool $version" "$tool $(jq -r --arg name "$tool" '.tools[] | select(.name == $name) | .pin' "$REPO_ROOT/bin/lib/tools.lock")"
    [[ $sha =~ ^[0-9a-f]{64}$ ]] || { echo "$tool: ${key}_SHA256 is no sha256" >&2; return 1; }
    source=$(jq -r --arg name "$tool" '.tools[] | select(.name == $name) | .source.arch' "$REPO_ROOT/bin/lib/tools.lock")
    [[ $source == *"echo \"$sha  "* && $source == *x86_64-unknown-linux-musl.tar.gz* ]] ||
      { echo "$tool: ${key}_SHA256 is not the one tools.lock checks its Linux archive by" >&2; return 1; }
    grep -qxF "      - name: Install $tool \${{ env.${key}_VERSION }}" <<<"$block"
    grep -qF "echo \"\$${key}_SHA256  \$archive\" | sha256sum -c -" <<<"$block"
  done
  grep -qxF '          echo "$RUNNER_TEMP/rust-bin" >>"$GITHUB_PATH"' <<<"$block"
  installs_comment_check "$ci" "$block" arch x86_64
  # The toolchain rust-toolchain.toml pins, then the base, then the check: --changed with a base,
  # whole with none.
  grep -qxF '          rustup toolchain install' <<<"$block"
  assert_equal "$(ci_step rust 'Name the base' | sed '/^        run: |$/,$d')" "      - name: Name the base
        env:
          WHOLE: \${{ inputs.whole }}
          QUEUE_BASE_SHA: \${{ github.event.merge_group.base_sha }}"
  assert_equal "$(grep -E "^        if: env\.RUST_BASE [!=]= ''\$|run: tests/run" <<<"$block")" \
    "        if: env.RUST_BASE != ''
        run: tests/run rust --changed \"\$RUST_BASE\"
        if: env.RUST_BASE == ''
        run: tests/run rust"
  (($(grep -nxF '          rustup toolchain install' <<<"$block" | cut -d: -f1) < $(grep -n 'run: tests/run rust' <<<"$block" | head -n 1 | cut -d: -f1)))
  # Bubblewrap, and the runner's leave to start it, before the checks that run the link fetcher's
  # sandbox tests, and only for a change that has any to run, or on a trial commit, which runs
  # them whatever it changes.
  assert_equal "$(sed -n '/^      - name: Install bubblewrap /,/^      - name: Start the runner/p' <<<"$block" | sed '1,2d;$d')" \
    '          if [[ -n ${RUST_BASE:-} && $GITHUB_EVENT_NAME != merge_group ]]; then
            paths=$(tests/run rust --changed "$RUST_BASE" --list)
            [[ -n $paths ]] || exit 0
          fi
          sudo tests/ci-apt-update
          sudo apt-get -o Acquire::Retries=5 install -y --no-install-recommends bubblewrap
          sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
          bwrap --version'
  # Then the runner user's systemd manager, for the Linux adapter's live service case, waited on
  # for at most 30 seconds and failing when it never answers, and only for a change that runs it,
  # or on a trial commit.
  assert_equal "$(sed -n "/^      - name: Start the runner user's systemd manager /,/^      - name: Check what/p" <<<"$block" | sed '1,2d;$d')" \
    '          if [[ -n ${RUST_BASE:-} && $GITHUB_EVENT_NAME != merge_group ]]; then
            paths=$(tests/run rust --changed "$RUST_BASE" --list)
            [[ -n $paths ]] || exit 0
          fi
          user=$(id -un)
          runtime=/run/user/$(id -u)
          sudo loginctl enable-linger "$user"
          for _ in $(seq 60); do
            if XDG_RUNTIME_DIR=$runtime systemctl --user show -p Version 2>"$RUNNER_TEMP/systemctl.err"; then
              echo "XDG_RUNTIME_DIR=$runtime" >>"$GITHUB_ENV"
              echo "AGENT_TEAM_LIVE_SYSTEMD=1" >>"$GITHUB_ENV"
              exit 0
            fi
            sleep 0.5
          done
          cat "$RUNNER_TEMP/systemctl.err" >&2
          echo "::error::no systemd user manager answered for $user within 30 s"
          exit 1'
  # No cache action and no sccache: the workspace builds in well under the limit.
  if grep -nE 'actions/cache|sccache' <<<"$block"; then echo "the rust job caches" >&2; return 1; fi
}

# What the rust job checks on each event: the steps' own scripts, where their if: holds, over a
# stand-in tests/run and tests/lease-spec. The trial commit's base is the queue's, so the workspace
# is picked there too, and the lease's spec is whole.
@test "CI's rust job checks what a change reaches on a pull request to dev and on a branch alike, the whole lease's spec on a trial commit too, and all of both with no base" {
  local label event ref whole queue lease asked name
  picking_checkout
  while IFS='|' read -r label event ref whole queue lease asked; do
    [[ $label != *'level with dev' ]] || git -C "${picking:?}/checkout" update-ref refs/remotes/origin/dev HEAD
    picking_run $'crates/a.rs\n' 0
    for name in 'Name the base' 'Check what the change reaches' \
      'Test the crates on a trial commit that reaches no Rust path' 'Check the whole workspace' \
      "Name the lease spec's check" "Check the lease's spec" "Check the lease's whole spec"; do
      picking_step_if rust "$name" GITHUB_EVENT_NAME="$event" GITHUB_BASE_REF="$ref" WHOLE="$whole" \
        QUEUE_BASE_SHA="$queue" STAND_IN_LEASE_LIST="$lease"
      assert_equal "$label, $name: $status $output" "$label, $name: 0 $output"
    done
    assert_equal "$label: $(sed "s/$picked_base/dev/g" "$picking/asked" | paste -sd';')" "$label: $asked"
  done <<'CASES'
a pull request to dev|pull_request|dev||||rust --changed dev;lease-spec --changed dev --list
a pull request to dev that reaches the lease|pull_request|dev|||specs/a.qnt|rust --changed dev;lease-spec --changed dev --list;lease-spec --changed dev
a builder's branch|workflow_dispatch||false|||rust --changed dev;lease-spec --changed dev --list
a builder's branch that reaches the lease|workflow_dispatch||false||specs/a.qnt|rust --changed dev;lease-spec --changed dev --list;lease-spec --changed dev
a trial commit|merge_group|||bbb222||rust --changed bbb222;rust --changed bbb222 --list;lease-spec
a pull request to main|pull_request|main||||rust;lease-spec
by hand with whole|workflow_dispatch||true|||rust;lease-spec
a branch level with dev|workflow_dispatch||false|||rust;lease-spec
CASES
}

@test "CI's rust job fails when it cannot name its base, and on a trial commit that names none" {
  picking_checkout
  picking_run '' 0
  picking_step rust 'Name the base' GITHUB_EVENT_NAME=merge_group QUEUE_BASE_SHA=
  assert_equal "$status:$(<"$picking/env")" 1:
  git -C "${picking:?}/checkout" update-ref -d refs/remotes/origin/dev
  picking_step rust 'Name the base' GITHUB_EVENT_NAME=workflow_dispatch QUEUE_BASE_SHA=
  assert_equal "$status:$(<"$picking/env")" 1:
}

# A crate's test may read a file that no Rust path names, so a trial commit runs the crates' tests
# when the check of what its change reaches ran nothing.
@test "CI's rust job runs the crates' tests on a trial commit that reaches no Rust path, right after its check" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block step dir=$BATS_TEST_TMPDIR/head label list asked
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  rust:$/,/^  [a-z_-]*:$/p' | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#')
  step=$(awk '/^      - /{step++} $0 == "      - name: Check what the change reaches" {base = step} base && step == base + 1' <<<"$block")
  assert_equal "$step" "      - name: Test the crates on a trial commit that reaches no Rust path
        if: github.event_name == 'merge_group'
        run: |
          paths=\$(tests/run rust --changed \"\$RUST_BASE\" --list)
          [[ -n \$paths ]] || tests/run rust --tests"
  # The script, as GitHub runs a run: step, over a stand-in tests/run that logs its arguments and
  # lists <list>.
  mkdir -p "$dir/tests"
  run_block <<<"$step" >"$dir/step.sh"
  shared_make rust-job-tests-run <<'EOF'
#!/usr/bin/env bash
echo "$*" >>asked
[[ $* != *--list ]] || printf '%s' "$STAND_IN_LIST"
EOF
  ln -f "$BATS_RUN_TMPDIR/shared/rust-job-tests-run" "$dir/tests/run"
  while IFS='|' read -r label list asked; do
    : >"$dir/asked"
    STAND_IN_LIST=$list RUST_BASE=aaa111 run -0 bash -c 'cd "$1" && bash -e step.sh' _ "$dir"
    assert_equal "$label: $(paste -sd, "$dir/asked")" "$label: $asked"
  done <<'CASES'
a change that reaches no Rust path||rust --changed aaa111 --list,rust --tests
a change that reaches a Rust path|Cargo.lock|rust --changed aaa111 --list
CASES
}

# The rust job holds the comment lines of bin/ and tests/ to the width on every event: with the
# base "Name the base" names, the walk against it too, and with none the whole tree.
@test "CI's rust job holds the comment lines of bin/ and tests/ to the width, right after it names the base" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  rust:$/,/^  [a-z_-]*:$/p' | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#')
  # The whole step after "Name the base": it has no if:, so it runs on every event.
  assert_equal "$(awk '/^      - /{step++} $0 == "      - name: Name the base" {base = step} base && step == base + 1' <<<"$block")" \
    '      - name: Hold the comment lines of bin/ and tests/ to the width
        run: comment-check width ${RUST_BASE:+--base "$RUST_BASE"}'
}

# After the workspace, the rust job checks the lease's Quint spec: on a pull request to dev and a
# builder's branch only when a change reaches a lease path, installing Java, Quint and Apalache only
# then, and on a trial commit and with no base whole; Quint, Apalache and Quint's Rust evaluator at
# tests/lease-spec's versions, each download checked by its sha256, and Apalache and the evaluator
# unpacked where Quint looks for them, so Quint downloads nothing.
@test "CI's rust job checks the lease's spec with pinned Java, Quint and Apalache, on a pull request and on a branch only when a lease path changed" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block line
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  rust:$/,/^  [a-z_-]*:$/p' | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#')
  grep -qxE '      JAVA_VERSION: "[0-9]+"' <<<"$block"
  grep -qxF '      QUINT_VERSION: 0.35.0' <<<"$block"
  grep -qxF '      APALACHE_VERSION: 0.62.4' <<<"$block"
  grep -qxE '      QUINT_SHA256: [0-9a-f]{64}' <<<"$block"
  grep -qxE '      APALACHE_SHA256: [0-9a-f]{64}' <<<"$block"
  grep -qxF '      QUINT_EVALUATOR_VERSION: 0.8.0' <<<"$block"
  grep -qxE '      QUINT_EVALUATOR_SHA256: [0-9a-f]{64}' <<<"$block"
  # The versions tests/lease-spec's header names.
  grep -qF 'quint (0.35.0, which uses Apalache 0.62.4' "$REPO_ROOT/tests/lease-spec"
  grep -qF 'its Rust evaluator 0.8.0' "$REPO_ROOT/tests/lease-spec"
  grep -qxE '      - uses: actions/setup-java@[0-9a-f]{40} # v[0-9.]+' <<<"$block"
  grep -qxF '          java-version: ${{ env.JAVA_VERSION }}' <<<"$block"
  grep -qxF '          echo "$QUINT_SHA256  $quint" | sha256sum -c -' <<<"$block"
  grep -qxF '          echo "$APALACHE_SHA256  $archive" | sha256sum -c -' <<<"$block"
  grep -qxF '          tar -xzf "$archive" -C "$RUNNER_TEMP/quint-home/apalache-dist-$APALACHE_VERSION"' <<<"$block"
  grep -qxF '          echo "$QUINT_EVALUATOR_SHA256  $evaluator" | sha256sum -c -' <<<"$block"
  grep -qxF '          tar -xzf "$evaluator" -C "$RUNNER_TEMP/quint-home/rust-evaluator-v$QUINT_EVALUATOR_VERSION" quint_evaluator' <<<"$block"
  grep -qxF '          echo "QUINT_HOME=$RUNNER_TEMP/quint-home" >>"$GITHUB_ENV"' <<<"$block"
  # Every curl retries, and each download is checked before it is used.
  while IFS= read -r line; do
    [[ $line == *'curl --retry 5 --retry-all-errors -fsSLo '* ]] || { echo "a curl that does not retry: $line" >&2; return 1; }
  done < <(grep 'curl ' <<<"$block")
  # With a base, but on a trial commit, only when tests/lease-spec --changed lists a lease path; the
  # install steps and the check only then, the check --changed there and whole otherwise.
  grep -qxF '            paths=$(tests/lease-spec --changed "$RUST_BASE" --list)' <<<"$block"
  assert_equal "$(grep -cxF "        if: env.LEASE_SPEC == '1'" <<<"$block")" 2
  assert_equal "$(grep -E 'LEASE_SPEC|run: tests/lease-spec' <<<"$block" | grep -v '^        if: env.LEASE_SPEC == .1.$')" \
    "          echo \"LEASE_SPEC=1\" >>\"\$GITHUB_ENV\"
        if: env.LEASE_SPEC == '1' && env.RUST_BASE != '' && github.event_name != 'merge_group'
        run: tests/lease-spec --changed \"\$RUST_BASE\"
        if: env.LEASE_SPEC == '1' && (env.RUST_BASE == '' || github.event_name == 'merge_group')
        run: tests/lease-spec"
  # After the workspace's check, and after the tools it needs.
  (($(grep -n 'run: tests/run rust$' <<<"$block" | cut -d: -f1) < $(grep -n 'run: tests/lease-spec' <<<"$block" | head -n 1 | cut -d: -f1)))
  (($(grep -n 'actions/setup-java@' <<<"$block" | cut -d: -f1) < $(grep -n 'run: tests/lease-spec' <<<"$block" | head -n 1 | cut -d: -f1)))
  (($(grep -nF 'echo "QUINT_HOME=' <<<"$block" | cut -d: -f1) < $(grep -n 'run: tests/lease-spec' <<<"$block" | head -n 1 | cut -d: -f1)))
}

# The toolkits job has the pinned toolchain, so the rust toolkit's real-cargo cases run there, and
# a skip of them fails.
@test "CI's toolkits job installs the pinned toolchain before the toolkit tests and requires the rust toolkit's real-cargo cases" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  toolkits:$/,/^  [a-z_-]*:$/p' | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#')
  grep -qxF '      RUST_TOOLKIT_TESTS: require' <<<"$block"
  (($(grep -nxF '          rustup toolchain install' <<<"$block" | cut -d: -f1) < $(grep -nxF '      - name: Run the toolkit tests' <<<"$block" | cut -d: -f1)))
}

# The browser scope's case skips without AGENT_TEAM_LIVE_SYSTEMD=1, so this step alone runs it.
@test "CI's toolkits job runs the browser scope's case live, in the runner user's systemd manager" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block step
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  toolkits:$/,/^  [a-z_-]*:$/p' | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#')
  step=$(awk '/^      - /{inside = 0} $0 == "      - name: Hold a worker\047s browsers to its systemd scope" {inside = 1} inside' <<<"$block")
  grep -qxF '          AGENT_TEAM_LIVE_SYSTEMD: "1"' <<<"$step"
  grep -qxF '          export XDG_RUNTIME_DIR=/run/user/$(id -u)' <<<"$step"
  grep -qxF '          sudo loginctl enable-linger "$(id -un)"' <<<"$step"
  grep -qxF '          node --test --test-timeout=300000 tests/toolkits/browser-scope.test.mjs' <<<"$step"
}

# The compile server's live cases skip without AGENT_TEAM_LIVE_SYSTEMD=1, so this step alone runs
# them.
@test "CI's toolkits job runs the compile server's cases live, in the runner user's systemd manager" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml block step
  block=$(sed -n '/^jobs:$/,$p' "$ci" | sed -n '/^  toolkits:$/,/^  [a-z_-]*:$/p' | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#')
  step=$(awk '/^      - /{inside = 0} $0 == "      - name: Hold the team\047s compile server to a unit of its own" {inside = 1} inside' <<<"$block")
  grep -qxF '          AGENT_TEAM_LIVE_SYSTEMD: "1"' <<<"$step"
  grep -qxF '          export XDG_RUNTIME_DIR=/run/user/$(id -u)' <<<"$step"
  grep -qxF '          sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0' <<<"$step"
  grep -qxF '          sudo loginctl enable-linger "$(id -un)"' <<<"$step"
  grep -qxF '          tests/vendor/bats-core/bin/bats tests/sccache-server-live.bats' <<<"$step"
  # Where the pinned sccache is installed.
  (($(grep -nxF '      - name: Install the pinned sccache' <<<"$block" | cut -d: -f1) < $(grep -nxF '      - name: Hold the team'\''s compile server to a unit of its own' <<<"$block" | cut -d: -f1)))
}

# Every job of ci.yml has a runner, and each is ubuntu-24.04, so no required check waits on a
# macOS runner.
@test "every CI job runs on Linux" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml ids runners
  ids=$(sed -n '/^jobs:$/,$s/^  \([a-z_-]*\):$/\1/p' "$ci")
  runners=$(sed -n '/^jobs:$/,$s/^    runs-on: \(.*\)$/\1/p' "$ci")
  assert_equal "$(wc -l <<<"$runners")" "$(wc -l <<<"$ids")"
  assert_equal "$(sort -u <<<"$runners")" ubuntu-24.04
}

# The checks <workflow file>'s jobs show, one a line, as GitHub names them: each job's id, which a
# job with a matrix shows alone when its run ends before the matrix expands, and after it, for each
# entry of the matrix's include, the id with the entry's values in parentheses.
workflow_checks() {
  awk '
    function entry() { if (values != "") print id " (" values ")"; values = "" }
    /^jobs:$/ { jobs = 1; next }
    !jobs { next }
    /^  [A-Za-z0-9_-]+:$/ { entry(); id = substr($1, 1, length($1) - 1); print id; next }
    /^          - [a-z_]+: / { entry(); values = $3; next }
    /^            [a-z_]+: / && values != "" { values = values ", " $2; next }
    /^    [a-z]/ { entry() }
    END { entry() }
  ' "$1"
}

# The checks no merge waits on (bin/lib/advisory-checks) are every check of the jobs of the
# workflows they come from, each named by its job's id, with its matrix values for a matrix job, an
# id no other workflow's job takes, and none a required check of agent-team, so they hold no PR and
# no queue. Of those workflows only rust-macos.yml runs on a merge queue's trial commit, so that
# rust-macos can be required by a settings change alone, and it is the one workflow with a macOS job
# that a pull request or a trial commit runs.
@test "bin/lib/advisory-checks names every job of the workflows it lists, none required, and no other workflow a PR or a trial commit runs has a macOS job" {
  local workflow check id listed required macos='' file expected json
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/projects.toml"
  run_bin -0 team project agent-team required_checks
  required=$output
  listed=$(grep -v -E '^[[:space:]]*(#|$)' "$REPO_ROOT/bin/lib/advisory-checks")
  expected='rust-macos.yml rust-paths
rust-macos.yml rust-macos
rust-macos-rerun.yml rust-macos-rerun
comment-check-release.yml release-version
comment-check-release.yml release-build
comment-check-release.yml release-build (x86_64-unknown-linux-musl, linux-amd64, ubuntu-24.04)
comment-check-release.yml release-build (aarch64-apple-darwin, darwin-arm64, macos-15)
comment-check-release.yml release-build (x86_64-apple-darwin, darwin-amd64, macos-15)
comment-check-release.yml release-publish
guide-pages.yml guide-pages'
  assert_equal "$listed" "$expected"
  json=$(jq -Rnc '[inputs | capture("^(?<workflow>[^ ]+) (?<check>.*)$")]' <<<"$expected")
  run -0 bash -c 'source "$1/bin/lib/team.sh" && advisory_checks agent-team' _ "$REPO_ROOT"
  assert_equal "$output" "$json"
  while read -r workflow check; do
    file=$REPO_ROOT/.github/workflows/$workflow
    [[ -f $file ]] || { echo "$workflow is no workflow" >&2; return 1; }
    # The workflow's jobs show the listed checks and no others, in its order, each named by its
    # job's id.
    assert_equal "$(workflow_checks "$file")" "$(sed -n "s/^${workflow//./\\.} //p" <<<"$listed")"
    # workflow_checks reads a matrix of include entries alone.
    if grep -A1 -x '      matrix:' "$file" | grep -vxE ' *(matrix|include):|--'; then
      echo "$workflow has a matrix that is no include list" >&2; return 1
    fi
    id=${check%% *}
    if grep -nE '^    name:' "$file"; then echo "$workflow names a job, so its check is not named by its id" >&2; return 1; fi
    if [[ $workflow != rust-macos.yml ]] && grep -nE '^\s*merge_group:' "$file"; then
      echo "$workflow runs on a merge queue's trial commit" >&2
      return 1
    fi
    jq -e --arg check "$check" 'index($check) | not' <<<"$required" >/dev/null || { echo "$check is a required check" >&2; return 1; }
    for file in "$REPO_ROOT"/.github/workflows/*.yml; do
      [[ ${file##*/} != "$workflow" ]] || continue
      # By its id or by a name of its own.
      if grep -nxF -e "  $id:" -e "    name: $id" "$file"; then echo "${file##*/} has a job $id too" >&2; return 1; fi
    done
  done <<<"$listed"
  for file in "$REPO_ROOT"/.github/workflows/*.yml; do
    grep -qE '^  (pull_request|merge_group):' "$file" || continue
    if grep -qE '^ +runs-on: .*macos' "$file"; then macos+=" ${file##*/}"; fi
  done
  assert_equal "$macos" " rust-macos.yml"
}

# The lines of one job of rust-macos.yml, its comments left out: rust_macos_job <id>
rust_macos_job() {
  sed -n '/^jobs:$/,$p' "$REPO_ROOT/.github/workflows/rust-macos.yml" |
    sed -n "/^  $1:\$/,/^  [a-z_-]*:\$/p" | sed '1!{/^  [a-z_-]*:$/d}' | grep -v '^ *#'
}

# The script of each run: | step among the workflow lines on stdin.
run_block() {
  awk 'in_run && /^( *$|          )/ { sub(/^          /, ""); print; next } { in_run = 0 }
    /^        run: \|$/ { in_run = 1 }'
}

# Run the rust-paths job's one run: | script, as GitHub runs a run: step (bash -e), in a checkout
# whose tests/run is a stand-in that logs its arguments to asked, prints <list> and exits <exit>,
# and whose git is a stand-in that names aaa111 as the merge commit's first parent:
# rust_paths_step <event> <trial commit's base> <list> <exit>
rust_paths_step() {
  local head=$BATS_TEST_TMPDIR/head step
  rm -rf "${head:?}"
  mkdir -p "$head/tests"
  step=$(rust_macos_job rust-paths | run_block)
  [[ -n $step ]] || { echo "rust-paths has no run: | step" >&2; return 1; }
  printf '%s\n' 'git() { [[ $* == "rev-parse HEAD^1" ]] && echo aaa111; }' "$step" >"$head/step.sh"
  cat >"$head/tests/run" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>asked
printf '%s' "$STAND_IN_LIST"
exit "$STAND_IN_EXIT"
EOF
  chmod +x "$head/tests/run"
  : >"$head/asked"
  : >"$head/output"
  run env EVENT="$1" QUEUE_BASE_SHA="$2" STAND_IN_LIST="$3" STAND_IN_EXIT="$4" \
    GITHUB_OUTPUT="$head/output" bash -c 'cd "$1" && bash -e step.sh' _ "$head"
}

@test "rust-paths answers no only when tests/run lists no Rust path since the base, a pull request's or a trial commit's, and yes by hand" {
  local head=$BATS_TEST_TMPDIR/head label event queue list base answer asked
  while IFS='|' read -r label event queue list base answer asked; do
    rust_paths_step "$event" "$queue" "$list" 0
    assert_equal "$label: $status $(paste -sd' ' "$head/output")" "$label: 0 base=$base reached=$answer"
    assert_equal "$label: $(<"$head/asked")" "$label: $asked"
  done <<'CASES'
a pull request that changes a Rust path|pull_request||crates/team/src/main.rs|aaa111|yes|rust --changed aaa111 --list
a pull request that changes none|pull_request|||aaa111|no|rust --changed aaa111 --list
a trial commit that changes a Rust path|merge_group|bbb222|Cargo.lock|bbb222|yes|rust --changed bbb222 --list
a trial commit that changes none|merge_group|bbb222||bbb222|no|rust --changed bbb222 --list
by hand|workflow_dispatch||||yes|
CASES
}

@test "rust-paths fails and answers nothing when tests/run cannot list the paths" {
  rust_paths_step pull_request '' '' 1
  assert_equal "$((status != 0))" 1
  assert_equal "$(<"$BATS_TEST_TMPDIR/head/output")" ''
}

# A checkout at <dir> with this checkout's bin/, tests/run and tests/ci-base, for a pull request
# behind its base: dev's last commit, which neither docs nor code holds, changes a Rust path, and
# the commit before it, tagged pushed, is the base as it was when each of the two was pushed. The
# branch docs changes no Rust path, and code changes one.
lagging_checkout() {
  local dir=$1 branch path
  mkdir -p "$dir/tests" "$dir/crates/own" "$dir/crates/later"
  copy_bin "$dir/bin"
  link_shared tests-run "$REPO_ROOT/tests/run" "$dir/tests/run"
  link_shared ci-base "$REPO_ROOT/tests/ci-base" "$dir/tests/ci-base"
  git -C "${dir:?}" init -q -b dev
  git -C "${dir:?}" add -A
  git -C "${dir:?}" commit -qm base
  git -C "${dir:?}" tag pushed
  for branch in docs:README.md code:crates/own/lib.rs; do
    path=${branch#*:}
    git -C "${dir:?}" checkout -qb "${branch%:*}" pushed
    echo change >"$dir/$path"
    git -C "${dir:?}" add "$path"
    git -C "${dir:?}" commit -qm "change $path"
  done
  git -C "${dir:?}" checkout -q dev
  mkdir -p "$dir/crates/later"
  echo change >"$dir/crates/later/lib.rs"
  git -C "${dir:?}" add crates/later/lib.rs
  git -C "${dir:?}" commit -qm later
}

# Run <command> in <checkout>, bash -e as GitHub runs a step, with the env: entries of the workflow
# lines <lines> that take an expression, each filled as for a pull request's run: its base.sha the
# tag pushed. Each NAME=value in the checkout's GITHUB_ENV file is set too:
# pr_run <checkout> <lines> <command>
pr_run() {
  local name expr value vars=() set_by_steps=()
  while read -r name expr; do
    case $expr in
      github.event_name) value=pull_request ;;
      github.event.pull_request.base.sha) value=$(git -C "${1:?}" rev-parse pushed) ;;
      github.event.merge_group.base_sha | inputs.whole) value='' ;;
      *) echo "no value for \${{ $expr }}" >&2; return 1 ;;
    esac
    vars+=("$name=$value")
  done < <(sed -n 's/^ *\([A-Z_]*\): \${{ \(.*\) }}$/\1 \2/p' <<<"$2")
  [[ ! -e $1.env ]] || mapfile -t set_by_steps <"$1.env"
  (cd "$1" && env GITHUB_EVENT_NAME=pull_request GITHUB_BASE_REF=dev "${vars[@]}" "${set_by_steps[@]}" \
    GITHUB_ENV="$1.env" GITHUB_OUTPUT="$1.output" bash -e -c "$3")
}

# The lines of one named step among a job's lines on stdin, none when it has no such step:
# named_step <name>
named_step() {
  awk -v name="      - name: $1" '/^      - / { in_step = ($0 == name) } in_step'
}

# GitHub checks out a pull request as the merge of its head into the base as it is now, while
# base.sha is the base when it was last pushed: a job that diffs from base.sha counts what other
# pull requests merged since as this one's.
@test "on a pull request behind its base, each Rust job counts the paths the pull request changes and none of the base's later commits" {
  local repo=$BATS_TEST_TMPDIR/pr label own answer step job job_env command
  lagging_checkout "$repo"
  while IFS='|' read -r label own answer; do
    git -C "${repo:?}" checkout -q --detach dev
    git -C "${repo:?}" merge -q --no-ff -m merge "$label"
    rm -f "$repo.env" "$repo.output"
    # ci.yml's rust job: the step that names the base, then what its later steps count from it.
    step=$(sed -n '/^jobs:$/,$p' "$REPO_ROOT/.github/workflows/ci.yml" | sed -n '/^  rust:$/,/^  [a-z_-]*:$/p' |
      named_step 'Name the base')
    pr_run "$repo" "$step" "$(run_block <<<"$step")"
    run -0 pr_run "$repo" '' 'tests/run rust --changed "$RUST_BASE" --list'
    assert_equal "$label, rust: $output" "$label, rust: $own"
    # rust-macos.yml: what rust-paths answers, then what rust-macos checks.
    rm -f "$repo.env"
    step=$(rust_macos_job rust-paths | named_step 'Ask whether the change reaches a Rust path')
    pr_run "$repo" "$step" "$(run_block <<<"$step")"
    assert_equal "$label, rust-paths: $(grep '^reached=' "$repo.output")" "$label, rust-paths: reached=$answer"
    job=$(rust_macos_job rust-macos)
    job_env=$(sed '/^    steps:$/,$d' <<<"$job")
    step=$(named_step 'Name the base' <<<"$job")
    [[ -z $step ]] || pr_run "$repo" "$job_env"$'\n'"$step" "$(run_block <<<"$step")"
    command=$(sed -n 's/^        run: \(tests\/run rust --changed .*\)$/\1/p' <<<"$job")
    run -0 pr_run "$repo" "$job_env" "$command --list"
    assert_equal "$label, rust-macos: $output" "$label, rust-macos: $own"
  done <<'CASES'
docs||no
code|crates/own/lib.rs|yes
CASES
}

# Only the data job takes a pull request's base.sha: the ranges it starts there end at the pull
# request's head, not at the merge commit a job checks out.
@test "no job diffs a pull request's merge commit from pull_request.base.sha, which lags it: only the data job takes it" {
  local uses
  uses=$(awk '
    FNR == 1 { jobs = 0; job = "-" }
    /^jobs:$/ { jobs = 1 }
    jobs && /^  [A-Za-z0-9_-]+:$/ { job = substr($1, 1, length($1) - 1) }
    !/^ *#/ && /pull_request\.base\.sha/ { n = split(FILENAME, part, "/"); print part[n] " " job }
  ' "$REPO_ROOT"/.github/workflows/*.yml | sort -u)
  assert_equal "$uses" 'ci.yml data'
}

# rust-macos has a run of its own with a conclusion, whatever rust-paths concluded: only a cancel
# skips it, since GitHub counts a skipped required check as a pass. It takes Linux only on an answer
# of exactly no, so a rust-paths that failed or answered nothing sends the work to a Mac.
@test "rust-macos runs unless its run was cancelled, on ubuntu-24.04 only when rust-paths answers exactly no and on macos-15 otherwise" {
  local paths job
  paths=$(rust_macos_job rust-paths)
  grep -qx '    runs-on: ubuntu-24.04' <<<"$paths"
  grep -qx '    timeout-minutes: 5' <<<"$paths"
  grep -qxF '      reached: ${{ steps.paths.outputs.reached }}' <<<"$paths"
  grep -qxF '      base: ${{ steps.paths.outputs.base }}' <<<"$paths"
  grep -qxF '        id: paths' <<<"$paths"
  # The checkout has the whole history, for the base, and keeps no credential.
  grep -qx '      - uses: actions/checkout@[0-9a-f]\{40\} # v[0-9.]*' <<<"$paths"
  grep -qxF '          fetch-depth: 0' <<<"$paths"
  grep -qxF '          persist-credentials: false' <<<"$paths"
  grep -qxF '          EVENT: ${{ github.event_name }}' <<<"$paths"
  grep -qxF '          QUEUE_BASE_SHA: ${{ github.event.merge_group.base_sha }}' <<<"$paths"
  job=$(rust_macos_job rust-macos)
  grep -qxF '    needs: rust-paths' <<<"$job"
  assert_equal "$(grep -E '^    if:' <<<"$job")" '    if: ${{ !cancelled() }}'
  assert_equal "$(grep -E '^    runs-on:' <<<"$job")" \
    "    runs-on: \${{ needs.rust-paths.outputs.reached == 'no' && 'ubuntu-24.04' || 'macos-15' }}"
}

@test "on an answer of no, rust-macos runs only the step that says no Rust path changed since the base rust-paths names" {
  local job conditions step
  job=$(rust_macos_job rust-macos)
  # Each step's if:, in order: the first runs on no alone, and every other is skipped on it.
  conditions=$(sed -n '/^    steps:$/,$p' <<<"$job" | awk '
    /^      - / { if (seen) print condition; seen = 1; condition = "none" }
    /^        if: / { condition = substr($0, 13) }
    END { if (seen) print condition }')
  assert_equal "$(head -n 1 <<<"$conditions")" "needs.rust-paths.outputs.reached == 'no'"
  (($(wc -l <<<"$conditions") > 1))
  if tail -n +2 <<<"$conditions" | grep -vE "^needs\.rust-paths\.outputs\.reached != 'no'( && [^|]*)?\$"; then
    echo "a step of rust-macos runs on an answer of no" >&2
    return 1
  fi
  step=$(sed -n '/^    steps:$/,$p' <<<"$job" | awk '/^      - / { n++ } n == 1')
  grep -qxF '          BASE: ${{ needs.rust-paths.outputs.base }}' <<<"$step"
  run -0 env BASE=aaa111 bash -e -c "$(run_block <<<"$step")"
  assert_equal "$output" 'no Rust path changed since aaa111: nothing to check on macOS'
}

# The macOS Rust job runs the rust job's check, on a pull request or a trial commit only what
# reaches a Rust path since its base, and by hand the whole workspace, with tools.lock's macOS
# cargo-nextest and cargo-deny, each archive checked by the lock's SHA-256, comment-check installed
# by the lock's own command, and Homebrew's Bash and GNU tools, which the team's scripts run on
# there.
@test "the macOS Rust job runs tests/run rust on what a change reaches, whole by hand, with tools.lock's macOS cargo-nextest, cargo-deny and comment-check and the pinned toolchain" {
  local file=$REPO_ROOT/.github/workflows/rust-macos.yml block tool key version sha source
  [[ -f $file ]] || { echo "rust-macos.yml is missing" >&2; return 1; }
  block=$(rust_macos_job rust-macos)
  grep -qx '    timeout-minutes: 15' <<<"$block"
  grep -qx '      - uses: actions/checkout@[0-9a-f]\{40\} # v[0-9.]*' <<<"$block"
  grep -qxF '          fetch-depth: 0' <<<"$block"
  grep -qxF '          persist-credentials: false' <<<"$block"
  grep -qxF '        run: brew install bash coreutils findutils gnu-sed grep flock jq' <<<"$block"
  for tool in cargo-nextest cargo-deny; do
    key=$(tr a-z- A-Z_ <<<"$tool")
    version=$(sed -n "s/^      ${key}_VERSION: //p" <<<"$block")
    sha=$(sed -n "s/^      ${key}_SHA256: //p" <<<"$block")
    assert_equal "$tool $version" "$tool $(jq -r --arg name "$tool" '.tools[] | select(.name == $name) | .pin' "$REPO_ROOT/bin/lib/tools.lock")"
    [[ $sha =~ ^[0-9a-f]{64}$ ]] || { echo "$tool: ${key}_SHA256 is no sha256" >&2; return 1; }
    source=$(jq -r --arg name "$tool" '.tools[] | select(.name == $name) | .source.macos' "$REPO_ROOT/bin/lib/tools.lock")
    [[ $source == *"echo \"$sha  "* && $source == *apple-darwin.tar.gz* ]] ||
      { echo "$tool: ${key}_SHA256 is not the one tools.lock checks its macOS archive by" >&2; return 1; }
    grep -qxF "      - name: Install $tool \${{ env.${key}_VERSION }}" <<<"$block"
    grep -qF "echo \"\$${key}_SHA256  \$archive\" | shasum -a 256 -c -" <<<"$block"
  done
  grep -qxF '          echo "$RUNNER_TEMP/rust-bin" >>"$GITHUB_PATH"' <<<"$block"
  installs_comment_check "$file" "$block" macos arm64
  grep -qxF '          rustup toolchain install' <<<"$block"
  # Its base is ci.yml's rust job's on a pull request to dev and on a trial commit, and it always
  # has one, as a run by hand skips the step.
  assert_equal "$(named_step 'Name the base' <<<"$block")" "      - name: Name the base
        if: needs.rust-paths.outputs.reached != 'no' && github.event_name != 'workflow_dispatch'
        env:
          EVENT: \${{ github.event_name }}
          QUEUE_BASE_SHA: \${{ github.event.merge_group.base_sha }}
        run: |
          base=\$QUEUE_BASE_SHA
          [[ \$EVENT != pull_request ]] || base=\$(git rev-parse HEAD^1)
          [[ -n \$base ]]
          echo \"RUST_BASE=\$base\" >>\"\$GITHUB_ENV\""
  assert_equal "$(grep -E "workflow_dispatch'\$|run: tests/run" <<<"$block")" \
    "        if: needs.rust-paths.outputs.reached != 'no' && github.event_name != 'workflow_dispatch'
        if: needs.rust-paths.outputs.reached != 'no' && github.event_name != 'workflow_dispatch'
        run: tests/run rust --changed \"\$RUST_BASE\"
        if: needs.rust-paths.outputs.reached != 'no' && github.event_name == 'workflow_dispatch'
        run: tests/run rust"
  # No cache action and no sccache, as the Linux job.
  if grep -nE 'actions/cache|sccache' <<<"$block"; then echo "the macOS Rust job caches" >&2; return 1; fi
}

# The rerun workflow follows the macOS Rust workflow by its name, when a run of it ends, for a
# first attempt that reads failure or cancelled, as a run of one job that succeeded and one that was
# cancelled may read either. Its token has actions: write alone, it checks out nothing, and
# its script takes the run's values, a branch's name among them, from the environment alone, since
# workflow_run runs with a write token whoever's run it follows.
@test "the macOS Rust job's rerun follows only a failed or cancelled first attempt of its run, has actions: write alone, checks out nothing and splices no value into its script" {
  local file=$REPO_ROOT/.github/workflows/rust-macos-rerun.yml name block
  [[ -f $file ]] || { echo "rust-macos-rerun.yml is missing" >&2; return 1; }
  name=$(sed -n 's/^name: //p' "$REPO_ROOT/.github/workflows/rust-macos.yml")
  assert_equal "$(sed -n '/^on:$/,/^[^ ]/s/^  \([a-z_]*\):.*$/\1/p' "$file")" workflow_run
  grep -qxF "    workflows: [\"$name\"]" "$file"
  grep -qxF '    types: [completed]' "$file"
  grep -qxF 'permissions: {}' "$file"
  block=$(sed -n '/^jobs:$/,$p' "$file" | grep -v '^ *#')
  assert_equal "$(sed -n '/^    permissions:$/,/^    [a-z]/s/^      //p' <<<"$block")" "actions: write"
  grep -qxF "    if: (github.event.workflow_run.conclusion == 'failure' || github.event.workflow_run.conclusion == 'cancelled') && github.event.workflow_run.run_attempt == 1" <<<"$block"
  grep -qxF '    runs-on: ubuntu-24.04' <<<"$block"
  grep -qx '    timeout-minutes: [1-9][0-9]*' <<<"$block"
  if grep -nE 'uses:' <<<"$block"; then echo "the rerun runs an action" >&2; return 1; fi
  assert_equal "$(grep -F '${{' <<<"$block" | sed 's/^ *//')" \
    'GH_TOKEN: ${{ github.token }}
GH_REPO: ${{ github.repository }}
RUN_ID: ${{ github.event.workflow_run.id }}
BRANCH: ${{ github.event.workflow_run.head_branch }}
EVENT: ${{ github.event.workflow_run.event }}'
}

# Run the rerun workflow's one run: | script, as GitHub runs a run: step (bash -e), on run 7001 of
# acme/code for a pull request of feat/x, its gh answering the run's first attempt's jobs from
# <jobs> (JSON, or empty for a read that fails) and the newest run of that branch and event as
# <newest>, and logging each call: rerun_step <jobs> <newest>
rerun_step() {
  local script=$BATS_TEST_TMPDIR/rerun.sh
  run_block <"$REPO_ROOT/.github/workflows/rust-macos-rerun.yml" >"$script"
  [[ -s $script ]] || { echo "rust-macos-rerun.yml has no run: | step" >&2; return 1; }
  printf '%s' "$1" >"$STUB_FIXTURES/jobs.json"
  printf '{"workflow_runs": [{"id": %s}]}' "$2" >"$STUB_FIXTURES/runs.json"
  cat >"$STUB_FIXTURES/gh.sh" <<'EOF'
file='' filter='' previous=''
for arg; do
  case $arg in
    repos/acme/code/actions/runs/7001/attempts/1/jobs) file=$STUB_FIXTURES/jobs.json ;;
    repos/acme/code/actions/workflows/rust-macos.yml/runs) file=$STUB_FIXTURES/runs.json ;;
    repos/acme/code/actions/runs/7001/rerun) exit 0 ;;
  esac
  [[ $previous != --jq ]] || filter=$arg
  previous=$arg
done
[[ -n $file && -s $file ]] || { echo "gh: HTTP 502: $*" >&2; exit 1; }
jq -r "$filter" "$file"
EOF
  rm -f "$STUB_CALLS/gh.log"
  run env GH_TOKEN=x GH_REPO=acme/code RUN_ID=7001 BRANCH=feat/x EVENT=pull_request bash -e "$script"
}

# A job GitHub found no hosted runner for, as its jobs API gave T724's run 47316261195: cancelled,
# with runner_id 0 and no step.
UNTAKEN_MAC='{"name": "rust-macos", "conclusion": "cancelled", "runner_id": 0, "runner_name": "", "steps": []}'
UNTAKEN_PATHS='{"name": "rust-paths", "conclusion": "cancelled", "runner_id": 0, "runner_name": "", "steps": []}'
PATHS_OK='{"name": "rust-paths", "conclusion": "success", "runner_id": 1000025790, "steps": [{"conclusion": "success"}]}'

@test "a macOS Rust run whose rust-macos no runner took is rerun, whatever rust-paths concluded, asked first for the newest run of its branch and event" {
  local label paths
  while IFS='|' read -r label paths; do
    rerun_step "{\"jobs\": [$paths, $UNTAKEN_MAC]}" 7001
    assert_equal "$label: $status" "$label: 0"
    assert_equal "$label: $(jq -c 'select(index("POST"))' "$STUB_CALLS/gh.log")" \
      "$label: "'["api","-X","POST","repos/acme/code/actions/runs/7001/rerun"]'
    assert_equal "$label: $(jq -c 'select(index("GET")) | [.[] | select(test("^(branch|event|per_page)="))]' "$STUB_CALLS/gh.log")" \
      "$label: "'["branch=feat/x","event=pull_request","per_page=1"]'
  done <<CASES
rust-paths succeeded|$PATHS_OK
rust-paths failed|{"name": "rust-paths", "conclusion": "failure", "runner_id": 1000025790, "steps": [{"conclusion": "failure"}]}
no runner took rust-paths either|$UNTAKEN_PATHS
CASES
}

# A rerun joins its run's concurrency group, where it would cancel a newer run of the same ref.
@test "a macOS Rust run is left as it ended when a runner took rust-macos or it has none, when a newer run of its branch exists, or when its jobs cannot be read" {
  local label jobs newest fails
  while IFS='|' read -r label fails newest jobs; do
    rerun_step "$jobs" "$newest"
    assert_equal "$label: $((status != 0))" "$label: $fails"
    assert_equal "$label: $(jq -c 'select(index("POST"))' "$STUB_CALLS/gh.log")" "$label: "
  done <<CASES
a step failed|0|7001|{"jobs": [$PATHS_OK, {"name": "rust-macos", "conclusion": "failure", "runner_id": 1000025792, "steps": [{"conclusion": "failure"}]}]}
the time limit cancelled a running job|0|7001|{"jobs": [$PATHS_OK, {"name": "rust-macos", "conclusion": "cancelled", "runner_id": 1000025808, "steps": [{"conclusion": "cancelled"}]}]}
a runner took the job and reported no step|0|7001|{"jobs": [$PATHS_OK, {"name": "rust-macos", "conclusion": "cancelled", "runner_id": 1000025808, "steps": []}]}
the job failed before a runner, as for a spending limit|0|7001|{"jobs": [$PATHS_OK, {"name": "rust-macos", "conclusion": "failure", "runner_id": 0, "steps": []}]}
a runner took rust-macos and none took rust-paths|0|7001|{"jobs": [$UNTAKEN_PATHS, {"name": "rust-macos", "conclusion": "failure", "runner_id": 1000025792, "steps": [{"conclusion": "failure"}]}]}
the run has no rust-macos job|0|7001|{"jobs": [$UNTAKEN_PATHS]}
the run has no job|0|7001|{"jobs": []}
a newer run exists|0|7002|{"jobs": [$PATHS_OK, $UNTAKEN_MAC]}
the jobs read fails|1|7001|
CASES
}

# The comment checker's release (comment-check-release.yml) publishes comment-check-v<version> once
# per version, so its steps are run here as GitHub runs a run: step (bash -e): no test runs the
# workflow, and its first real run comes only after a merge.
RELEASE_WORKFLOW=.github/workflows/comment-check-release.yml

# Run the run: | script of the release workflow's step named <name> in the current directory, with
# <assignment>s in its environment, for the repository acme/code: release_step <name>
# [<assignment>...]
release_step() {
  local script=$BATS_TEST_TMPDIR/step.sh
  awk -v name="      - name: $1" '
    in_run && /^( *$|          )/ { sub(/^          /, ""); print; next }
    { in_run = 0 }
    /^      - / { here = ($0 == name) }
    here && /^        run: \|$/ { in_run = 1 }' "$REPO_ROOT/$RELEASE_WORKFLOW" >"$script"
  [[ -s $script ]] || { echo "$RELEASE_WORKFLOW has no step '$1' with a run: | script" >&2; return 1; }
  run env GH_TOKEN=x GH_REPO=acme/code "${@:2}" bash -e "$script"
}

# The repository's releases are <releases>, a JSON array as GitHub's API lists them, or empty for a
# list that fails; gh takes every change to them: release_gh <releases>
release_gh() {
  printf '%s' "$1" >"$STUB_FIXTURES/releases.json"
  rm -f "$STUB_CALLS/gh.log"
  stub_script gh <<'EOF'
case "$1 $2" in
  'api --paginate')
    [[ $3 == repos/acme/code/releases && $4 == --jq ]] || { echo "gh: unplanned: $*" >&2; exit 1; }
    [[ -s $STUB_FIXTURES/releases.json ]] || { echo 'gh: HTTP 502' >&2; exit 1; }
    jq -r "$5" "$STUB_FIXTURES/releases.json" ;;
  'api -X' | 'release create' | 'release edit') ;;
  *) echo "gh: unplanned: $*" >&2; exit 1 ;;
esac
EOF
}

# The calls that changed a release, one JSON array of arguments per line.
release_changes() {
  jq -c 'select(.[1] != "--paginate")' "$STUB_CALLS/gh.log"
}

@test "the comment checker's release is built only for a version not yet published, a leftover draft of it among those, and a list of releases that fails builds nothing" {
  local label releases want output_file=$BATS_TEST_TMPDIR/github-output
  stub_command cargo
  stub_reply cargo '{"packages": [{"name": "teamd", "version": "9.9.9"}, {"name": "comment-check", "version": "1.2.3"}]}'
  while IFS='|' read -r label want releases; do
    release_gh "$releases"
    : >"$output_file"
    release_step "Read the version and whether it is published" GITHUB_OUTPUT="$output_file"
    assert_equal "$label: $status" "$label: 0"
    assert_equal "$label: $(<"$output_file")" "$label: version=1.2.3
build=$want"
    assert_equal "$label: $(release_changes)" "$label: "
  done <<'CASES'
nothing is released|true|[]
another version is published|true|[{"id": 1, "tag_name": "comment-check-v1.2.2", "draft": false}]
a draft of the version is left over|true|[{"id": 2, "tag_name": "comment-check-v1.2.3", "draft": true}]
the version is published|false|[{"id": 3, "tag_name": "comment-check-v1.2.3", "draft": false}]
CASES
  release_gh ''
  : >"$output_file"
  release_step "Read the version and whether it is published" GITHUB_OUTPUT="$output_file"
  ((status != 0))
  assert_equal "$(<"$output_file")" ""
  grep -qxF "    if: needs.release-version.outputs.build == 'true'" "$REPO_ROOT/$RELEASE_WORKFLOW"
}

@test "each build of the comment checker's release fails a binary that prints another version, and runs an Intel Mac binary only where the runner can" {
  local label target arch_status printed want
  stub_command arch
  cd "$BATS_TEST_TMPDIR"
  while IFS='|' read -r label target arch_status printed want; do
    stub_reply arch '' "$arch_status"
    mkdir -p "target/$target/release"
    printf '#!/bin/sh\necho "%s"\n' "$printed" >"target/$target/release/comment-check"
    chmod +x "target/$target/release/comment-check"
    release_step "Check the binary's version" VERSION=1.2.3 TARGET="$target"
    assert_equal "$label: $((status != 0))" "$label: $want"
  done <<'CASES'
the version|x86_64-unknown-linux-musl|1|comment-check 1.2.3|0
another version|x86_64-unknown-linux-musl|1|comment-check 1.2.30|1
another version on an arm Mac|aarch64-apple-darwin|1|comment-check 1.2.2|1
another version on an Intel build the runner runs|x86_64-apple-darwin|0|comment-check 1.2.2|1
an Intel build the runner cannot run|x86_64-apple-darwin|1|comment-check 1.2.2|0
CASES
}

@test "each archive of the comment checker's release is named by version and platform and holds the binary at its root" {
  local platforms
  cd "$BATS_TEST_TMPDIR"
  mkdir -p target/aarch64-apple-darwin/release
  echo binary >target/aarch64-apple-darwin/release/comment-check
  chmod +x target/aarch64-apple-darwin/release/comment-check
  release_step "Pack the archive" VERSION=1.2.3 TARGET=aarch64-apple-darwin PLATFORM=darwin-arm64
  assert_equal "$status" 0
  assert_equal "$(tar -tzf comment-check-v1.2.3-darwin-arm64.tar.gz)" comment-check
  platforms=$(awk '$1 == "-" && $2 == "target:" { target = $3 } $1 == "platform:" { print target, $2 }' "$REPO_ROOT/$RELEASE_WORKFLOW")
  assert_equal "$platforms" $'x86_64-unknown-linux-musl linux-amd64\naarch64-apple-darwin darwin-arm64\nx86_64-apple-darwin darwin-amd64'
}

@test "the comment checker's release deletes a leftover draft of its version, drafts the three archives with their SHA-256s and publishes last, and never touches a published release" {
  local releases platform files=()
  cd "$BATS_TEST_TMPDIR"
  mkdir release
  for platform in linux-amd64 darwin-arm64 darwin-amd64; do
    echo "$platform" >"release/comment-check-v1.2.3-$platform.tar.gz"
    files+=("comment-check-v1.2.3-$platform.tar.gz")
  done
  releases='[{"id": 1, "tag_name": "comment-check-v1.2.2", "draft": false},
    {"id": 2, "tag_name": "comment-check-v1.2.3", "draft": true},
    {"id": 4, "tag_name": "comment-check-v1.2.4", "draft": true}]'
  release_gh "$releases"
  release_step "Publish the release, draft first" VERSION=1.2.3 GITHUB_SHA=abc123
  assert_equal "$status" 0
  assert_equal "$(release_changes)" "$(
    jq -cn '["api", "-X", "DELETE", "repos/acme/code/releases/2"]'
    jq -cn '["release", "create", "comment-check-v1.2.3", "--draft", "--target", "abc123", "--title",
      "comment-check-v1.2.3", "--notes-file", "notes.md"] + $ARGS.positional + ["SHA256SUMS"]' --args "${files[@]}"
    jq -cn '["release", "edit", "comment-check-v1.2.3", "--draft=false"]'
  )"
  assert_equal "$(cat release/SHA256SUMS)" "$(cd release && sha256sum "${files[@]}")"
  assert_contains "$(<release/notes.md)" "$(<release/SHA256SUMS)"

  release_gh '[{"id": 3, "tag_name": "comment-check-v1.2.3", "draft": false}]'
  release_step "Publish the release, draft first" VERSION=1.2.3 GITHUB_SHA=abc123
  assert_equal "$status" 0
  assert_equal "$(release_changes)" ""

  release_gh ''
  release_step "Publish the release, draft first" VERSION=1.2.3 GITHUB_SHA=abc123
  ((status != 0))
  assert_equal "$(release_changes)" ""

  rm release/comment-check-v1.2.3-darwin-amd64.tar.gz
  release_gh '[]'
  release_step "Publish the release, draft first" VERSION=1.2.3 GITHUB_SHA=abc123
  ((status != 0))
  assert_equal "$(release_changes)" ""
}

@test "the comment checker's release reads by default, gives contents: write to its publishing job alone, runs one at a time cancelling none, and only from dev" {
  local file=$REPO_ROOT/$RELEASE_WORKFLOW
  assert_equal "$(sed -n '/^permissions:$/,/^[a-z]/s/^  //p' "$file")" "contents: read"
  assert_equal "$(awk '!/^ *#/ && /^  [a-z-]+:$/ { job = $1 } !/^ *#/ && /: write$/ { print job, $1, $2 }' "$file")" \
    "release-publish: contents: write"
  assert_equal "$(sed -n '/^concurrency:$/,/^[a-z]/s/^  //p' "$file")" $'group: comment-check-release\ncancel-in-progress: false'
  grep -qxF "    if: github.ref == 'refs/heads/dev'" "$file"
}

# A hung job ends long before GitHub's 6-hour default, and one that runs bats outlives tests/run's
# file limit, so tests/run names the hung file before the job dies.
@test "every CI job sets a whole-number timeout-minutes, above tests/run's file limit wherever it runs bats" {
  local ci=$REPO_ROOT/.github/workflows/ci.yml file_limit id ids limits runs
  file_limit=$(sed -n 's/.*file_minutes=\${TESTS_FILE_MINUTES:-\([0-9]*\)}.*/\1/p' "$REPO_ROOT/tests/run")
  [[ $file_limit =~ ^[1-9][0-9]*$ ]] || { echo "tests/run names no default file limit" >&2; return 1; }
  ids=$(sed -n '/^jobs:$/,$s/^  \([a-z_-]*\):$/\1/p' "$ci")
  [[ -n $ids ]]
  for id in $ids; do
    limits=$(ci_job "$id" | sed -n 's/^    timeout-minutes: \(.*\)$/\1/p')
    [[ $limits =~ ^[1-9][0-9]*$ ]] || { echo "$id sets no one whole-number timeout-minutes: '$limits'" >&2; return 1; }
    # A job that only lists the files it would run (--list) runs none.
    runs=$(ci_job "$id" | grep -v -e '--list' || true)
    if grep -q 'tests/run bats' <<<"$runs"; then
      ((limits > file_limit)) || { echo "$id runs bats with a $limits-minute limit, not above tests/run's $file_limit" >&2; return 1; }
    fi
  done
}

# Every tests/*.bats file lands in exactly one shard, tests/run's shard is tests/shards' own, and
# the shards' weights stay within the heaviest file's of each other.
@test "tests/run's bats shards split every file once, evenly by tests/shards' weights" {
  local all k lists='' loads
  unset TEAM_HOME
  run -0 --separate-stderr "$REPO_ROOT/tests/shards" 3
  local split=$output
  for k in 1 2 3; do
    run -0 --separate-stderr "$REPO_ROOT/tests/run" bats --shard "$k/3" --list
    [[ -n $output ]]
    assert_equal "$output" "$(awk -F'\t' -v k="$k" '$1 == k { print $3 }' <<<"$split")"
    lists+=$output$'\n'
  done
  all=$(cd "$REPO_ROOT" && printf '%s\n' tests/*.bats | sort)
  assert_equal "$(sort <<<"${lists%$'\n'}")" "$all"
  loads=$(awk -F'\t' '{ load[$1] += $2; if ($2 > top) top = $2 }
    END { min = -1; for (k in load) { if (load[k] > max) max = load[k]; if (min < 0 || load[k] < min) min = load[k] }
      print max - min, top }' <<<"$split")
  read -r spread heaviest <<<"$loads"
  ((spread <= heaviest)) || { echo "the shards differ by $spread, more than the heaviest file's $heaviest" >&2; return 1; }
  for k in '--shard 0/3' '--shard 4/3' '--shard 1/0' '--shard 1/3x' '--list' '--shard' '--shard 1/3 --list x' '--shard 1/3 --files' '--shard 1/3 --files x y' '--shard 1/3 --list --files x' '--files x'; do
    # shellcheck disable=SC2086 # each form splits into its words
    run -2 --separate-stderr "$REPO_ROOT/tests/run" bats $k
    assert_equal "$stderr" "run: usage: tests/run [shellcheck [--changed [<base>] [--list]]|bats [--shard <k>/<n> [--files <file>] [--list]|--changed [<base>] [--list]|--clock-ahead <days> --touched <base> [--shard <k>/<n>] [--list]]|toolkits [--changed [<base>] [--list]]|rust [--changed [<base>] [--list]|--tests]]"
  done
  run -2 --separate-stderr "$REPO_ROOT/tests/run" toolkits --shard 1/3
  for k in '' 0 3x '3 4' 'update x' 'update 1 2' plan 'plan 0' 'plan x' 'plan 4 4' 'plan 4 --files' 'plan 4 --files a b' 'plan 4 --list a'; do
    # shellcheck disable=SC2086 # each form splits into its words
    run -2 --separate-stderr "$REPO_ROOT/tests/shards" $k
    assert_equal "$stderr" "shards: usage: tests/shards <n> | tests/shards plan <jobs> [--files <file>] | tests/shards update [--to <file>] [<run id>]"
  done
}

# A checkout of its own for tests/shards plan: tests/shards, bin/ and one bats file for each of the
# seconds given, which its timings.tsv names for both platforms: planned_checkout <copy>
# <seconds>...
planned_checkout() {
  local copy=$1 seconds n=0
  shift
  rm -rf "${copy:?}"
  mkdir -p "$copy/tests"
  copy_bin "$copy/bin"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  printf 'file\tlinux\tmacos\n' >"$copy/timings.tsv"
  for seconds; do
    n=$((n + 1))
    : >"$copy/tests/f$n.bats"
    printf 'tests/f%s.bats\t%s\t%s\n' "$n" "$seconds" "$seconds" >>"$copy/timings.tsv"
  done
}

# plan <copy> <jobs>: the planner on the copy's own timings, outside GitHub Actions
plan() {
  TESTS_TIMINGS=$1/timings.tsv GITHUB_ACTIONS='' run -0 --separate-stderr "$1/tests/shards" plan "$2"
}

# so_many <n> <seconds>: <seconds>, <n> times over, a word each
so_many() { local i; for ((i = 0; i < $1; i++)); do echo "$2"; done; }

# CI's shards stay well inside their job's time limit however the suite grows: the planner names
# the fewest, from 3, whose largest ends within 30 minutes by the timings, its files started as
# tests/run starts them, the heaviest first, as many at once as the runner has CPUs.
@test "tests/shards plan names the fewest shards, from 3, whose largest ends within 30 minutes by the timings" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  # A light suite keeps three.
  planned_checkout "$copy" 60 60 60 60
  plan "$copy" 4
  assert_equal "$output" $'count=3\nshards=[1,2,3]'
  # Forty files of 15 minutes, four at once: eight a shard is 30 minutes exactly, so five shards.
  # shellcheck disable=SC2046 # one word each
  planned_checkout "$copy" $(so_many 40 900)
  plan "$copy" 4
  assert_equal "$output" $'count=5\nshards=[1,2,3,4,5]'
  assert_equal "$stderr" "$(printf 'tests/shards: shard %s/5: 30.0 minutes of 30, 8 files\n' 1 2 3 4 5)"
  # Eight at once, three do.
  plan "$copy" 8
  assert_equal "$output" $'count=3\nshards=[1,2,3]'
  # A shard ends with its last file, not at its seconds over the files at once: five files of 1000
  # seconds are 20.8 minutes of four slots' time, and 33.3 minutes to run.
  # shellcheck disable=SC2046
  planned_checkout "$copy" $(so_many 15 1000)
  plan "$copy" 4
  assert_equal "$output" $'count=4\nshards=[1,2,3,4]'
  assert_equal "$(head -n 1 <<<"$stderr")" "tests/shards: shard 1/4: 16.7 minutes of 30, 4 files"
}

# No count of shards fits a file longer than the budget: the planner stops at eight and says so, on
# GitHub as a warning annotation, and CI runs them all the same.
@test "tests/shards plan stops at 8 shards when one still passes 30 minutes, and warns" {
  local copy=$BATS_TEST_TMPDIR/copy warning
  unset TEAM_HOME
  planned_checkout "$copy" 1900 10 10 10 10 10 10 10
  warning="tests/shards: shard 1/8 takes 31.7 minutes by the timings, over its 30 even at 8 shards: split or speed up its slowest files"
  plan "$copy" 4
  assert_equal "$output" $'count=8\nshards=[1,2,3,4,5,6,7,8]'
  assert_equal "$(tail -n 1 <<<"$stderr")" "$warning"
  TESTS_TIMINGS=$copy/timings.tsv GITHUB_ACTIONS=true run -0 --separate-stderr "$copy/tests/shards" plan 4
  assert_equal "$output" $'count=8\nshards=[1,2,3,4,5,6,7,8]'
  assert_equal "$(tail -n 1 <<<"$stderr")" "::warning title=bats shard over budget::$warning"
}

# plan_files <copy> <jobs> <file>...: the planner for the bats files named, one per line in a list
# the copy keeps, on the copy's own timings, outside GitHub Actions
plan_files() {
  local copy=$1 jobs=$2
  shift 2
  if (($#)); then printf '%s\n' "$@" >"$copy/list"; else : >"$copy/list"; fi
  TESTS_TIMINGS=$copy/timings.tsv GITHUB_ACTIONS='' run -0 --separate-stderr "$copy/tests/shards" plan "$jobs" --files "$copy/list"
}

# f_names <n>: tests/f1.bats to tests/f<n>.bats, a line each, the files planned_checkout makes
f_names() { local i; for ((i = 1; i <= $1; i++)); do echo "tests/f$i.bats"; done; }

# future-clock's own count: the planner takes the files a change touches, counts only them toward
# each shard's end, and starts from one shard, since a light change needs no more.
@test "tests/shards plan --files names the fewest shards, from 1, whose largest ends within 30 minutes counting only the listed files" {
  local copy=$BATS_TEST_TMPDIR/copy listed
  unset TEAM_HOME
  # Two light files, and none at all, plan one shard where the whole suite plans three.
  planned_checkout "$copy" 60 60 60 60
  plan_files "$copy" 4 tests/f1.bats tests/f2.bats
  assert_equal "$output" $'count=1\nshards=[1]'
  assert_equal "$stderr" "tests/shards: shard 1/1: 1.0 minutes of 30, 2 files"
  plan_files "$copy" 4
  assert_equal "$output" $'count=1\nshards=[1]'
  assert_equal "$stderr" "tests/shards: shard 1/1: 0.0 minutes of 30, 0 files"
  plan "$copy" 4
  assert_equal "$output" $'count=3\nshards=[1,2,3]'
  # Ten files of 15 minutes, four at once: one shard is 45 minutes, two (five files each) 30.
  # shellcheck disable=SC2046 # one word each
  planned_checkout "$copy" $(so_many 10 900)
  mapfile -t listed < <(f_names 10)
  plan_files "$copy" 4 "${listed[@]}"
  assert_equal "$output" $'count=2\nshards=[1,2]'
  assert_equal "$stderr" "$(printf 'tests/shards: shard %s/2: 30.0 minutes of 30, 5 files\n' 1 2)"
  # A few of them fit one: the files not listed weigh nothing, however heavy.
  plan_files "$copy" 4 tests/f1.bats tests/f2.bats tests/f3.bats tests/f4.bats
  assert_equal "$output" $'count=1\nshards=[1]'
  # The whole suite's list plans what the suite's own plan does when that is above the floor.
  # shellcheck disable=SC2046
  planned_checkout "$copy" $(so_many 40 900)
  mapfile -t listed < <(f_names 40)
  plan_files "$copy" 4 "${listed[@]}"
  assert_equal "$output" $'count=5\nshards=[1,2,3,4,5]'
  # A name that is no file of tests/ counts for nothing.
  plan_files "$copy" 4 tests/none.bats
  assert_equal "$output" $'count=1\nshards=[1]'
}

# Still over its 30 minutes at 8 shards, a listed file is warned of as the suite's is.
@test "tests/shards plan --files stops at 8 shards when one still passes 30 minutes, and warns" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  planned_checkout "$copy" 1900 10 10
  plan_files "$copy" 4 tests/f1.bats tests/f2.bats
  assert_equal "$output" $'count=8\nshards=[1,2,3,4,5,6,7,8]'
  assert_equal "$(tail -n 1 <<<"$stderr")" "tests/shards: shard 1/8 takes 31.7 minutes by the timings, over its 30 even at 8 shards: split or speed up its slowest files"
  # A list that is no file is refused.
  TESTS_TIMINGS=$copy/timings.tsv run -1 --separate-stderr "$copy/tests/shards" plan 4 --files "$copy/no-such-list"
  assert_equal "$stderr" "shards: cannot read the list of files $copy/no-such-list"
}

# The committed timings, which CI splits by when it cannot read a run's, plan within the budget on
# a runner's four CPUs.
@test "the committed timings plan every shard within its 30 minutes on four CPUs" {
  local shard limit times file
  unset TEAM_HOME TESTS_TIMINGS
  # 30 minutes half again as slow ends inside the shard job's own limit.
  limit=$(sed -n '/^  test-shards:$/,/^  [a-z_-]*:$/s/^    timeout-minutes: \([0-9]*\)$/\1/p' "$REPO_ROOT/.github/workflows/ci.yml")
  ((limit * 2 > 30 * 3)) || { echo "test-shards' limit, '$limit' minutes, is not above 1.5 times 30" >&2; return 1; }
  # The margin the docs state is the limit's own, to two decimals.
  times=$(awk -v limit="$limit" 'BEGIN { printf "%.2f", limit / 30 }')
  for file in tests/shards tests/README.md .github/workflows/ci.yml; do
    grep -qF "a runner $times times as slow" "$REPO_ROOT/$file" ||
      { echo "$file does not say that a runner $times times as slow reaches test-shards' $limit minutes" >&2; return 1; }
  done
  GITHUB_ACTIONS='' run -0 --separate-stderr "$REPO_ROOT/tests/shards" plan 4
  assert_contains "$output" "count="
  while IFS= read -r shard; do
    [[ $shard =~ ^'tests/shards: shard '[0-9]+/[0-9]+': '([0-9]+)\.([0-9])' minutes of 30, ' ]] || { echo "no shard's line: $shard" >&2; return 1; }
    ((10#${BASH_REMATCH[1]}${BASH_REMATCH[2]} <= 300)) || { echo "$shard" >&2; return 1; }
  done <<<"$stderr"
}

@test "a shard with no file, n above the file count, lists none and passes, running nothing" {
  unset TEAM_HOME
  run -0 --separate-stderr "$REPO_ROOT/tests/run" bats --shard 900/900 --list
  assert_equal "$output" ""
  run -0 --separate-stderr "$REPO_ROOT/tests/run" bats --shard 900/900
  assert_contains "$output" "bats: shard 900/900 has no file"
  [[ $output != *"not ok"* ]]
}

# A checkout of its own for tests/run bats --changed, committed as its base: this checkout's bin/
# with team-zzalpha and team-zzbeta, which runs it, and tests/ with each one's bats file, one
# naming team-zzalpha, repo.bats, coordinator-manual.bats and other.bats, which reaches neither,
# and a vendored bats that runs no test but logs each file to $STUB_CALLS/bats-ran.
changed_checkout() {
  local copy=$1 name
  mkdir -p "$copy/tests/vendor/bats-core/bin" "$copy/sops"
  copy_bin "$copy/bin"
  link_shared tests-run "$REPO_ROOT/tests/run" "$copy/tests/run"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  ln "$(shared changed-bats <<'SH'
#!/usr/bin/env bash
echo "${1##*/}" >>"$STUB_CALLS/bats-ran"
echo "ok 1 a test of ${1##*/}"
SH
)" "$copy/tests/vendor/bats-core/bin/bats"
  ln "$(shared changed-alpha <<<$'#!/usr/bin/env bash\necho alpha')" "$copy/bin/team-zzalpha"
  ln "$(shared changed-beta <<<$'#!/usr/bin/env bash\n"$(dirname "$0")/team-zzalpha"')" "$copy/bin/team-zzbeta"
  for name in team-zzalpha team-zzbeta repo coordinator-manual other; do
    echo "@test \"$name\" { true; }" >"$copy/tests/$name.bats"
  done
  echo '@test "it runs team-zzalpha" { true; }' >"$copy/tests/names-alpha.bats"
  echo '# the rules' >"$copy/sops/rules.md"
  git -C "${copy:?}" init -q
  git -C "${copy:?}" add -A
  git -C "${copy:?}" commit -qm base
  git -C "${copy:?}" tag base
}

# A change to one script reaches its own file, every file naming it, its caller's file, and
# repo.bats and coordinator-manual.bats for a change under bin/; committed since the base or in
# the working tree alike.
@test "tests/run bats --changed lists the files a change to a script reaches, its callers' among them, and runs none with --list" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  changed_checkout "$copy"
  local reached=$'tests/coordinator-manual.bats\ntests/names-alpha.bats\ntests/repo.bats\ntests/team-zzalpha.bats\ntests/team-zzbeta.bats'
  rm "$copy/bin/team-zzalpha"
  printf '#!/usr/bin/env bash\necho alpha again\n' >"$copy/bin/team-zzalpha"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" "$reached"
  [[ ! -e $STUB_CALLS/bats-ran ]]
  git -C "${copy:?}" switch -qc work
  git -C "${copy:?}" commit -qam 'change team-zzalpha'
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" "$reached"
  [[ ! -e $STUB_CALLS/bats-ran ]]
  # The base defaults to origin/dev.
  git -C "${copy:?}" update-ref refs/remotes/origin/dev base
  run -0 --separate-stderr "$copy/tests/run" bats --changed --list
  assert_equal "$output" "$reached"
}

# Without --list, the selection is printed, then run as tests/run bats runs every file.
@test "tests/run bats --changed runs the files it reaches, after their list, and none when no path changed" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  export TEAM_JOBS=2
  changed_checkout "$copy"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" ""
  run -0 --separate-stderr "$copy/tests/run" bats --changed base
  assert_contains "$output" "bats: no path changed since base, so no file runs"
  [[ ! -e $STUB_CALLS/bats-ran ]]
  echo 'more' >>"$copy/sops/rules.md"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base
  assert_equal "$(head -n 2 <<<"$output")" $'bats --changed base: 1 of 6 files\n  tests/repo.bats'
  assert_contains "$output" "ok tests/repo.bats ("
  assert_contains "$output" "bats: 1 tests passed; 0 of 1 files failed"
  assert_equal "$(cat "$STUB_CALLS/bats-ran")" repo.bats
  # Its directory of the files' output is gone once it exits.
  assert_equal "$(ls -A "$TMPDIR")" ""
}

# A skipped test counts as passed, and its line is named after the file lines, since a file's ok
# line never shows it.
@test "tests/run bats names each skipped test after the file lines, and counts it as passed" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  changed_checkout "$copy"
  ln -f "$(shared skipping-bats <<'SH'
#!/usr/bin/env bash
printf '%s\n' 1..3 "ok 1 runs" "ok 2 with a real Chrome # skip no Chrome on this machine" "ok 3 bare # skip"
SH
)" "$copy/tests/vendor/bats-core/bin/bats"
  changed_rebase "$copy"
  echo 'more' >>"$copy/sops/rules.md"
  TEAM_JOBS=2 run -0 --separate-stderr "$copy/tests/run" bats --changed base
  assert_equal "$(grep -A 3 '^ok tests/repo.bats (' <<<"$output" | tail -n 3)" \
    "tests/repo.bats: ok 2 with a real Chrome # skip no Chrome on this machine
tests/repo.bats: ok 3 bare # skip
bats: 3 tests passed; 0 of 1 files failed"
}

# A test's "timing: " line on fd 3 is named after the file lines of a file that passed, since a
# file's ok line never shows it; a failed file's whole output is printed, so it is not named twice.
@test "tests/run bats names each timing line of a passed file after the file lines, and no other line" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  changed_checkout "$copy"
  ln -f "$(shared timing-bats <<'SH'
#!/usr/bin/env bash
printf '%s\n' 1..1 "timing: best of 3: 0.50 s against 0.30 s" "an ordinary line" "ok 1 runs"
SH
)" "$copy/tests/vendor/bats-core/bin/bats"
  changed_rebase "$copy"
  echo 'more' >>"$copy/sops/rules.md"
  TEAM_JOBS=2 run -0 --separate-stderr "$copy/tests/run" bats --changed base
  assert_equal "$(grep -A 2 '^ok tests/repo.bats (' <<<"$output" | tail -n 2)" \
    "tests/repo.bats: timing: best of 3: 0.50 s against 0.30 s
bats: 1 tests passed; 0 of 1 files failed"
  assert_equal "$(grep -c 'an ordinary line' <<<"$output")" 0
}

# Commits the copy's working tree and moves its base tag there, so a test's fixture files are no
# change.
changed_rebase() {
  git -C "${1:?}" add -A
  git -C "${1:?}" commit -qm fixture
  git -C "${1:?}" tag -f base >/dev/null
}

# A change outside the code's scripts, tests and settings (sops/, a new file there) reaches
# repo.bats, and the bats files that name its path.
@test "tests/run bats --changed reaches repo.bats from sops/, and the files naming the changed path" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  changed_checkout "$copy"
  echo 'more' >>"$copy/sops/rules.md"
  echo '# new' >"$copy/sops/new.md"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" tests/repo.bats
  echo '@test "it reads the rules" { grep -q rules "$BATS_TEST_DIRNAME/../sops/rules.md"; }' >"$copy/tests/manual.bats"
  git -C "${copy:?}" checkout -q -- sops/rules.md
  changed_rebase "$copy"
  echo 'more' >>"$copy/sops/rules.md"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/manual.bats\ntests/repo.bats'
}

# tests/toolkit-reads reads the files under each of the three directories, so any one of them can
# put an inward test off tests/toolkit-inward; the test that runs the scan is this checkout's own.
@test "tests/run bats --changed reaches the inward tests' scan from toolkits/, servers/ and tests/toolkits/" {
  local copy=$BATS_TEST_TMPDIR/copy path
  unset TEAM_HOME
  changed_checkout "$copy"
  cp "$REPO_ROOT/tests/toolkit-reads.bats" "$copy/tests/toolkit-reads.bats"
  changed_rebase "$copy"
  for path in toolkits/zz.md toolkits/frontend/proto/zz.mjs servers/zz.mjs tests/toolkits/zz.test.mjs \
    tests/toolkits/helpers/zz.mjs tests/toolkit-reads tests/toolkit-inward; do
    mkdir -p "$copy/${path%/*}"
    echo '// new' >"$copy/$path"
    run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
    assert_equal "$path: $output" "$path: "$'tests/repo.bats\ntests/toolkit-reads.bats'
    rm "$copy/$path"
  done
}

# A whole-suite path reaches every file: bin/lib/team.sh, and each file of bin/ it reads or runs
# in its code, as every script that sources it does.
@test "tests/run bats --changed reaches every file from bin/lib/team.sh and from each file it reads or runs" {
  local copy=$BATS_TEST_TMPDIR/copy path
  unset TEAM_HOME
  changed_checkout "$copy"
  ln "$(shared changed-records <<<$'#!/usr/bin/env bash\nsource "$(dirname "$0")/lib/team.sh"\ncommit_records x')" "$copy/bin/team-zzrecords"
  echo '@test "team-zzrecords" { true; }' >"$copy/tests/team-zzrecords.bats"
  changed_rebase "$copy"
  for path in bin/lib/team.sh bin/lib/tool-dirs bin/lib/records bin/lib/guarded bin/team; do
    cp --remove-destination "$REPO_ROOT/$path" "$copy/$path"
    echo '# changed' >>"$copy/$path"
    run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
    assert_equal "$output" "$(cd "$copy" && printf '%s\n' tests/*.bats | LC_ALL=C sort)"
    git -C "${copy:?}" checkout -q -- "$path"
  done
}

# A bats file runs the built Rust programs without naming a crate, so what they are built from, the
# list bin/lib/teamd.sh holds for a stale build, reaches every file, and is read from there: an
# entry added to it does too. A crate's own tests/ directory, which no program is built from, does
# not, while a tests directory deeper in its sources does.
@test "tests/run bats --changed reaches every file from what the Rust programs are built from, but not from a crate's own tests" {
  local copy=$BATS_TEST_TMPDIR/copy path sources every
  unset TEAM_HOME
  changed_checkout "$copy"
  mkdir -p "$copy/crates/zzcrate/src/tests" "$copy/crates/zzcrate/tests" "$copy/crates-other" "$copy/zzsource"
  rm "$copy/bin/lib/teamd.sh"
  sed -E 's/^(_teamd_sources=\(.*)\)$/\1 zzsource)/' "$REPO_ROOT/bin/lib/teamd.sh" >"$copy/bin/lib/teamd.sh"
  mapfile -t sources < <(bash -c 'source "$1" && printf "%s\n" "${_teamd_sources[@]}"' _ "$copy/bin/lib/teamd.sh")
  [[ " ${sources[*]} " == *" crates "*" zzsource "* ]]
  changed_rebase "$copy"
  every=$(cd "$copy" && printf '%s\n' tests/*.bats | LC_ALL=C sort)
  for path in "${sources[@]}" crates/zzcrate/src/lib.rs crates/zzcrate/src/tests/deep.rs crates/zzcrate/build.rs; do
    [[ ! -d $copy/$path ]] || path+=/zznew
    # A new file takes the place of one of bin/, which is a link to the shared copy.
    rm -f "$copy/$path"
    echo '# changed' >"$copy/$path"
    run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
    assert_equal "$path: $output" "$path: $every"
    rm "$copy/$path"
    git -C "${copy:?}" checkout -q -- .
  done
  for path in crates/zzcrate/tests/api.rs crates-other/lib.rs; do
    echo '// changed' >"$copy/$path"
    run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
    assert_equal "$path: $output" "$path: tests/repo.bats"
    rm "$copy/$path"
  done
}

# What says how CI runs the suite reaches every file, as tests/run and tests/shards do.
@test "tests/run bats --changed reaches every file from CI's workflow and from tests/ci-base, not from another workflow" {
  local copy=$BATS_TEST_TMPDIR/copy path
  unset TEAM_HOME
  changed_checkout "$copy"
  mkdir -p "$copy/.github/workflows"
  for path in .github/workflows/ci.yml tests/ci-base; do
    echo '# changed' >"$copy/$path"
    run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
    assert_equal "$path: $output" "$path: $(cd "$copy" && printf '%s\n' tests/*.bats | LC_ALL=C sort)"
    rm "$copy/$path"
  done
  echo '# changed' >"$copy/.github/workflows/other.yml"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" tests/repo.bats
}

# A list given to the shards is split as the whole suite is, so its files land in the shards that
# tests/shards gives them, however the list orders or repeats them.
@test "tests/run bats --shard --files runs its shard's files of the list, the shards' lists together the list, each file once" {
  local copy=$BATS_TEST_TMPDIR/copy k split lists='' list=$BATS_TEST_TMPDIR/picked mine
  unset TEAM_HOME
  changed_checkout "$copy"
  # The last line has no newline.
  printf 'tests/repo.bats\ntests/other.bats\ntests/names-alpha.bats\ntests/repo.bats\ntests/team-zzbeta.bats' >"$list"
  split=$("$copy/tests/shards" 2)
  for k in 1 2; do
    mine=$(awk -F'\t' -v k="$k" '$1 == k { print $3 }' <<<"$split" | grep -xE 'tests/(repo|other|names-alpha|team-zzbeta)\.bats')
    run -0 --separate-stderr "$copy/tests/run" bats --shard "$k/2" --files "$list" --list
    assert_equal "$output" "$mine"
    lists+=$output$'\n'
    [[ ! -e $STUB_CALLS/bats-ran ]]
    TEAM_JOBS=2 run -0 --separate-stderr "$copy/tests/run" bats --shard "$k/2" --files "$list"
    assert_contains "$output" "bats: $(wc -l <<<"$mine") tests passed; 0 of $(wc -l <<<"$mine") files failed"
    assert_equal "$(LC_ALL=C sort "$STUB_CALLS/bats-ran")" "$(LC_ALL=C sort <<<"${mine//tests\//}")"
    rm "$STUB_CALLS/bats-ran"
  done
  assert_equal "$(LC_ALL=C sort <<<"${lists%$'\n'}")" $'tests/names-alpha.bats\ntests/other.bats\ntests/repo.bats\ntests/team-zzbeta.bats'

  # A shard with none of the list's files, the list counting each once, and an empty list.
  printf 'tests/repo.bats\ntests/repo.bats\n' >"$list"
  k=$(awk -F'\t' '$3 == "tests/repo.bats" { print 3 - $1 }' <<<"$split")
  run -0 --separate-stderr "$copy/tests/run" bats --shard "$k/2" --files "$list" --list
  assert_equal "$output" ""
  run -0 --separate-stderr "$copy/tests/run" bats --shard "$k/2" --files "$list"
  assert_equal "$(head -n 1 <<<"$output")" "bats: shard $k/2 has none of the 1 files listed"
  : >"$list"
  run -0 --separate-stderr "$copy/tests/run" bats --shard 1/2 --files "$list"
  assert_equal "$(head -n 1 <<<"$output")" "bats: shard 1/2 has none of the 0 files listed"
  [[ ! -e $STUB_CALLS/bats-ran ]]
}

@test "tests/run bats --shard --files refuses a list it cannot read, or a line that is no bats file of the checkout, and runs none" {
  local copy=$BATS_TEST_TMPDIR/copy list=$BATS_TEST_TMPDIR/picked line
  unset TEAM_HOME
  changed_checkout "$copy"
  echo '@test "hidden" { true; }' >"$copy/tests/.hidden.bats"
  for line in "$BATS_TEST_TMPDIR/none" "$BATS_TEST_TMPDIR"; do
    run -1 --separate-stderr "$copy/tests/run" bats --shard 1/1 --files "$line"
    assert_equal "$stderr" "run: cannot read the list of files $line"
  done
  for line in tests/none.bats repo.bats tests/run tests/../tests/repo.bats "$copy/tests/repo.bats" ' tests/repo.bats' tests/.hidden.bats ''; do
    printf 'tests/repo.bats\n%s\ntests/other.bats\n' "$line" >"$list"
    run -1 --separate-stderr "$copy/tests/run" bats --shard 1/1 --files "$list"
    assert_equal "$stderr" "run: line 2 of $list is no tests/<name>.bats of $copy: '$line'"
    assert_equal "$output" ""
  done
  run -1 --separate-stderr "$copy/tests/run" bats --shard 1/1 --files "$list" --list
  assert_equal "$output" ""
  [[ ! -e $STUB_CALLS/bats-ran ]]
}

# The tools' lock and its jq module, which the library does not read, reach the files naming them
# and those of the files under bin/ that do, not every file. Each of the two names the other, so
# either reaches the files naming one of them.
@test "tests/run bats --changed reaches the files naming tools.lock or tools.jq from either, not every file" {
  local copy=$BATS_TEST_TMPDIR/copy path
  unset TEAM_HOME
  changed_checkout "$copy"
  echo '@test "the pins" { grep -q pin "$REPO_ROOT/bin/lib/tools.lock"; }' >"$copy/tests/names-lock.bats"
  echo '@test "the module" { grep -q def "$REPO_ROOT/bin/lib/tools.jq"; }' >"$copy/tests/names-module.bats"
  echo '@test "the doctor" { team-doctor --json; }' >"$copy/tests/crash.bats"
  changed_rebase "$copy"
  for path in bin/lib/tools.lock bin/lib/tools.jq; do
    cp --remove-destination "$REPO_ROOT/$path" "$copy/$path"
    echo >>"$copy/$path"
    run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
    assert_equal "$output" "tests/coordinator-manual.bats
tests/crash.bats
tests/names-lock.bats
tests/names-module.bats
tests/repo.bats"
    git -C "${copy:?}" checkout -q -- "$path"
  done
}

# A script the library runs, whose own change reaches every file (above), is still followed as a
# caller like any other script when what it runs changes.
@test "tests/run bats --changed follows a script the library runs as a caller of what it runs" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  changed_checkout "$copy"
  cp --remove-destination "$REPO_ROOT/bin/team-level" "$copy/bin/team-level"
  echo '"$(dirname "$0")/team-zzalpha"' >>"$copy/bin/team-level"
  echo '@test "the level" { true; }' >"$copy/tests/team-level.bats"
  changed_rebase "$copy"
  rm "$copy/bin/team-zzalpha"
  printf '#!/usr/bin/env bash\necho alpha again\n' >"$copy/bin/team-zzalpha"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/coordinator-manual.bats\ntests/names-alpha.bats\ntests/repo.bats\ntests/team-level.bats\ntests/team-zzalpha.bats\ntests/team-zzbeta.bats'
}

# A doctor check reaches what bin/team-doctor reaches: the bats files naming team-doctor, beyond
# the doctor's own.
@test "tests/run bats --changed reaches the files naming team-doctor from a doctor check" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  changed_checkout "$copy"
  echo 'report "x" PASS "fine"' >"$copy/bin/lib/doctor.d/010-zzx.sh"
  echo '@test "the doctor after a crash" { team-doctor --json; }' >"$copy/tests/crash.bats"
  changed_rebase "$copy"
  echo 'report "x" FAIL "not fine"' >"$copy/bin/lib/doctor.d/010-zzx.sh"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/coordinator-manual.bats\ntests/crash.bats\ntests/repo.bats'
}

# A bin/lib file reaches the bats files of each script naming lib/<it>, with a boundary, and of
# each script using a bin/lib file that uses it in turn, a .jq module through include.
@test "tests/run bats --changed follows a bin/lib file to its users, a jq module through include, and keeps lib/<name> bounded" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  changed_checkout "$copy"
  echo 'def zz: 1;' >"$copy/bin/lib/zzmod.jq"
  echo 'include "zzmod"; def zzuse: zz;' >"$copy/bin/lib/zzuse.jq"
  echo 'zz' >"$copy/bin/lib/zzkey"
  echo 'zz' >"$copy/bin/lib/zzkey-more"
  printf '#!/usr/bin/env bash\njq -L lib/zzuse.jq; cat lib/zzkey\n' >"$copy/bin/team-zzgamma"
  printf '#!/usr/bin/env bash\ncat lib/zzkey-more\n' >"$copy/bin/team-zzdelta"
  echo '@test "team-zzgamma" { true; }' >"$copy/tests/team-zzgamma.bats"
  echo '@test "team-zzdelta" { true; }' >"$copy/tests/team-zzdelta.bats"
  changed_rebase "$copy"
  echo 'def zz: 2;' >"$copy/bin/lib/zzmod.jq"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/coordinator-manual.bats\ntests/repo.bats\ntests/team-zzgamma.bats'
  git -C "${copy:?}" checkout -q -- bin/lib/zzmod.jq
  echo 'more' >>"$copy/bin/lib/zzkey"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/coordinator-manual.bats\ntests/repo.bats\ntests/team-zzgamma.bats'
}

# A helper reaches the bats files loading it, and those loading a helper that loads it, never one
# naming it in a comment; a template reaches the files naming its directory.
@test "tests/run bats --changed follows a helper to its loaders, past comments, and a template to the files naming its directory" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  changed_checkout "$copy"
  mkdir -p "$copy/tests/helpers" "$copy/templates/briefs"
  echo 'zzi() { true; }' >"$copy/tests/helpers/zzi.bash"
  echo 'source "$BATS_TEST_DIRNAME/helpers/zzi.bash"' >"$copy/tests/helpers/zzh.bash"
  printf 'load helpers/zzh\n@test "a" { true; }\n' >"$copy/tests/a-loads.bats"
  printf '# helpers/zzi is named in a comment only\n@test "b" { true; }\n' >"$copy/tests/b-mentions.bats"
  echo '# a brief' >"$copy/templates/briefs/x.md"
  printf '@test "briefs" { ls "$BATS_TEST_DIRNAME/../templates/briefs/"; }\n' >"$copy/tests/briefs-reader.bats"
  changed_rebase "$copy"
  echo 'zzi() { false; }' >"$copy/tests/helpers/zzi.bash"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/a-loads.bats\ntests/repo.bats'
  git -C "${copy:?}" checkout -q -- tests/helpers/zzi.bash
  echo '# a new brief' >"$copy/templates/briefs/y.md"
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/briefs-reader.bats\ntests/coordinator-manual.bats\ntests/repo.bats'
}

# Both sides of a rename drive the selection, in the working tree and committed alike, and so does
# a deleted path, by its name.
@test "tests/run bats --changed reaches from both sides of a rename and from a deleted path" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  changed_checkout "$copy"
  echo '# old' >"$copy/OLD.md"
  echo '@test "old" { cat OLD.md; }' >"$copy/tests/old-reader.bats"
  echo '@test "new" { cat NEW.md; }' >"$copy/tests/new-reader.bats"
  changed_rebase "$copy"
  git -C "${copy:?}" mv OLD.md NEW.md
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/new-reader.bats\ntests/old-reader.bats\ntests/repo.bats'
  git -C "${copy:?}" commit -qm rename
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/new-reader.bats\ntests/old-reader.bats\ntests/repo.bats'
  git -C "${copy:?}" switch -qc dropped base
  git -C "${copy:?}" rm -q bin/team-zzalpha
  git -C "${copy:?}" commit -qm 'drop team-zzalpha'
  run -0 --separate-stderr "$copy/tests/run" bats --changed base --list
  assert_equal "$output" $'tests/coordinator-manual.bats\ntests/names-alpha.bats\ntests/repo.bats\ntests/team-zzalpha.bats\ntests/team-zzbeta.bats'
}

@test "tests/run bats --changed refuses a base that is no commit, any word after --list, and a missing origin/dev" {
  local copy=$BATS_TEST_TMPDIR/copy k
  unset TEAM_HOME
  changed_checkout "$copy"
  for k in 'x/y' '--list --list' 'base --list x' 'base x' '--shard 1/3' '-x'; do
    # shellcheck disable=SC2086 # each form splits into its words
    run -2 --separate-stderr "$copy/tests/run" bats --changed $k
  done
  run -2 --separate-stderr "$copy/tests/run" bats --changed x/y
  assert_equal "$stderr" "run: --changed: no commit x/y; usage: tests/run [shellcheck [--changed [<base>] [--list]]|bats [--shard <k>/<n> [--files <file>] [--list]|--changed [<base>] [--list]|--clock-ahead <days> --touched <base> [--shard <k>/<n>] [--list]]|toolkits [--changed [<base>] [--list]]|rust [--changed [<base>] [--list]|--tests]]"
  run -2 --separate-stderr "$copy/tests/run" bats --shard 1/3 --changed
  run -1 --separate-stderr "$copy/tests/run" bats --changed --list
  assert_equal "$stderr" "run: no origin/dev to compare with in $copy: fetch it, or name a base (tests/run bats --changed <base>)"
}

# changed_checkout with a library, bin/lib/zzlib.sh, the library that sources it by a directive,
# bin/lib/zzmid.sh, the script that sources that one beside itself, bin/team-zzgamma, the bats file
# that sources zzlib.sh with ., and bin/team-zzdelta, which only names it; committed as the base.
# Its shellcheck is a stub, version 9.9.9, which logs its arguments. CI is set to true, so that each
# run checks every script it picks, whatever an earlier one passed (tests/shellcheck-passes.bats
# has the runs that reuse a pass).
shellcheck_checkout() {
  local copy=$1
  export CI=true
  changed_checkout "$copy"
  link_shared tests-shellcheck-passes "$REPO_ROOT/tests/shellcheck-passes" "$copy/tests/shellcheck-passes"
  echo 'zzlib() { true; }' >"$copy/bin/lib/zzlib.sh"
  printf '%s\n' '# shellcheck source=bin/lib/zzlib.sh' 'source "$TEAM_LIB/zzlib.sh"' >"$copy/bin/lib/zzmid.sh"
  printf '%s\n' '#!/usr/bin/env bash' 'source "$(dirname "${BASH_SOURCE[0]}")/lib/zzmid.sh" "$@"' >"$copy/bin/team-zzgamma"
  printf '%s\n' '#!/usr/bin/env bash' '# source lib/zzlib.sh, said a comment' 'cat "$(dirname "$0")/lib/zzlib.sh"' >"$copy/bin/team-zzdelta"
  printf '%s\n' 'setup() {' '  . "$BATS_TEST_DIRNAME/../bin/lib/zzlib.sh"' '}' '@test "zz" { zzlib; }' >"$copy/tests/zzlib.bats"
  changed_rebase "$copy"
  stub_command shellcheck
  echo 'if [[ $1 == --version ]]; then echo "version: 9.9.9"; fi' >"$STUB_FIXTURES/shellcheck.sh"
}

# The shellcheck stub's calls that checked something, sorted, since checks run at once log in any
# order.
shellcheck_calls() {
  grep -v '"--version"' "$STUB_CALLS/shellcheck.log" | LC_ALL=C sort
}

# One shellcheck reads its files one after another, so the whole tree's run is split a script to a
# process, none left out: the scripts are those a changed .shellcheckrc selects, which is every one.
@test "tests/run shellcheck hands every script, each once, to a shellcheck -x of its own" {
  local copy=$BATS_TEST_TMPDIR/copy every
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  echo 'disable=SC2016' >"$copy/.shellcheckrc"
  every=$("$copy/tests/run" shellcheck --changed base --list)
  assert_contains "$every" bin/team-zzgamma
  TEAM_JOBS=4 run -0 --separate-stderr "$copy/tests/run" shellcheck
  assert_equal "$(head -n 1 <<<"$output")" "shellcheck 9.9.9: $(wc -l <<<"$every") scripts"
  assert_equal "$(shellcheck_calls)" "$(awk '{ print "[\"-x\",\"" $0 "\"]" }' <<<"$every" | LC_ALL=C sort)"
}

# team-zzalpha's check waits up to 30 seconds for team-zzbeta's, so it passes its wait only when
# both run at once, and then finishes last while its findings print first. A check that starts while
# another holds $STUB_CALLS/busy overlaps it.
@test "tests/run shellcheck runs TEAM_JOBS checks at once, prints findings in the scripts' order and names a check that ended any other way" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  rm "$copy/bin/team-zzalpha" "$copy/bin/team-zzbeta"
  printf '#!/usr/bin/env bash\necho alpha again\n' >"$copy/bin/team-zzalpha"
  printf '#!/usr/bin/env bash\necho beta again\n' >"$copy/bin/team-zzbeta"
  cat >"$STUB_FIXTURES/shellcheck.sh" <<'SH'
case ${!#} in
  --version) echo 'version: 9.9.9' ;;
  bin/team-zzalpha)
    for ((i = 0; i < 300; i++)); do [[ ! -e $STUB_CALLS/beta-checked ]] || break; sleep 0.1; done
    [[ -e $STUB_CALLS/beta-checked ]] || echo 'alpha ran alone'
    echo 'alpha finding'
    exit 1
    ;;
  bin/team-zzbeta)
    echo 'beta finding'
    : >"$STUB_CALLS/beta-checked"
    exit 1
    ;;
esac
SH
  TEAM_JOBS=2 run -1 --separate-stderr "$copy/tests/run" shellcheck --changed base
  assert_equal "$(sed -n '/ finding$\| alone$/p' <<<"$output")" $'alpha finding\nbeta finding'
  cat >"$STUB_FIXTURES/shellcheck.sh" <<'SH'
case ${!#} in
  --version) echo 'version: 9.9.9' ;;
  *)
    mkdir "$STUB_CALLS/busy" 2>/dev/null || { echo 'two checks at once'; exit 0; }
    sleep 0.3
    rmdir "$STUB_CALLS/busy"
    [[ ${!#} != bin/team-zzbeta ]] || exit 137
    ;;
esac
SH
  TEAM_JOBS=1 run -1 --separate-stderr "$copy/tests/run" shellcheck --changed base
  [[ $output != *'two checks at once'* ]]
  assert_contains "$output" 'shellcheck: bin/team-zzbeta ended 137'
  [[ $output != *'bin/team-zzalpha ended'* ]]
}

# The scripts a change to bin/lib/zzlib.sh reaches in shellcheck_checkout's checkout: it, zzmid.sh,
# team-zzgamma and zzlib.bats, four, as shellcheck --changed would check.
touch_zzlib() {
  echo '# changed' >>"$1/bin/lib/zzlib.sh"
}

# A bin/team-heavy that logs each call's arguments to $STUB_CALLS/team-heavy and runs the command
# after the -- under TEAM_RUN_ENTRY, and a heavy run's under TEAM_HEAVY_HELD too, as the real one
# does once it admits it, committed into the base, with the working tree's other changes, so that
# it is no changed script.
heavy_logging_stub() {
  rm -f "$1/bin/team-heavy"
  ln "$(shared tests-run-shellcheck-heavy <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB_CALLS/team-heavy"
[[ $1 == test ]] || export TEAM_HEAVY_HELD=1
while [[ $1 != -- ]]; do shift; done
shift
TEAM_RUN_ENTRY=- exec "$@"
SH
)" "$1/bin/team-heavy"
  git -C "${1:?}" commit -qam 'a logging team-heavy'
  git -C "${1:?}" tag -f base >/dev/null
}

# Two runs at once, started one after the other, check their scripts one run's after the other's:
# each shellcheck logs "start <run>" and "end <run>" in one file, so two runs whose checks
# interleave show as more than two stretches of one run's lines. The second starts once the first
# has begun checking, and each of the first's checks goes on only once the second is seen, waiting
# for the lock or checking, so without the heavy-run lock they always overlap; a second not seen in
# 30 seconds logs a line that fails the test.
@test "tests/run shellcheck takes the heavy-run lock, so two runs' fan-outs never overlap" {
  local copy=$BATS_TEST_TMPDIR/copy first second
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  touch_zzlib "$copy"
  cat >"$STUB_FIXTURES/shellcheck.sh" <<'SH'
if [[ ${!#} == --version ]]; then echo 'version: 9.9.9'; exit 0; fi
echo "start $RUN_ID" >>"$STUB_CALLS/overlap"
if [[ $RUN_ID == first ]]; then
  for ((i = 0; i < 300; i++)); do
    ! grep -qs 'waiting up to .* for the heavy-run lock' "$BATS_TEST_TMPDIR/second.out" || break
    ! grep -q '^start second$' "$STUB_CALLS/overlap" || break
    sleep 0.1
  done
  ((i < 300)) || echo "start second-never-seen" >>"$STUB_CALLS/overlap"
fi
echo "end $RUN_ID" >>"$STUB_CALLS/overlap"
SH
  RUN_ID=first TEAM_JOBS=2 "$copy/tests/run" shellcheck --changed base >"$BATS_TEST_TMPDIR/first.out" 2>&1 3>&- &
  first=$!
  for ((i = 0; i < 300; i++)); do
    [[ -e $STUB_CALLS/overlap ]] && break
    sleep 0.1
  done
  [[ -e $STUB_CALLS/overlap ]]
  RUN_ID=second TEAM_JOBS=2 "$copy/tests/run" shellcheck --changed base >"$BATS_TEST_TMPDIR/second.out" 2>&1 3>&- &
  second=$!
  wait "$first"
  wait "$second"
  assert_equal "$(awk '$2 != last { print $2; last = $2 }' "$STUB_CALLS/overlap" | paste -sd' ' -)" "first second"
  assert_equal "$(grep -c '^start' "$STUB_CALLS/overlap")" 8
}

# The count at once is team-capacity jobs' (3 here, with four scripts to check), not nproc and not
# the number of scripts. Each check waits up to 30 seconds for three to have started, so three at
# once always read 3, then up to 2 seconds for a fourth, which starts before any has ended only
# when four run at once.
@test "tests/run shellcheck checks as many scripts at once as team-capacity jobs says" {
  local copy=$BATS_TEST_TMPDIR/copy
  shellcheck_checkout "$copy"
  rm -f "$copy/bin/team-capacity"
  ln "$(shared tests-run-shellcheck-capacity <<<$'#!/usr/bin/env bash\n[[ $1 == jobs ]] && echo 3')" "$copy/bin/team-capacity"
  heavy_logging_stub "$copy"
  touch_zzlib "$copy"
  cat >"$STUB_FIXTURES/shellcheck.sh" <<'SH'
if [[ ${!#} == --version ]]; then echo 'version: 9.9.9'; exit 0; fi
echo "start" >>"$STUB_CALLS/active"
for ((i = 0; i < 300; i++)); do
  (($(grep -c start "$STUB_CALLS/active") < 3)) || break
  sleep 0.1
done
for ((i = 0; i < 20; i++)); do
  (($(grep -c start "$STUB_CALLS/active") < 4)) || break
  sleep 0.1
done
echo "end" >>"$STUB_CALLS/active"
SH
  run -0 env -u TEAM_JOBS "$copy/tests/run" shellcheck --changed base
  assert_equal "$(awk '/start/ { n++ } /end/ { n-- } n > max { max = n } END { print max }' "$STUB_CALLS/active")" 3
}

# One or two scripts are never more than two checks, and a lock's wait, behind a suite or a gate's
# end-to-end run, would cost more than they do, so they wait for room alone, as a test run; three
# or more wait for the lock, which names the run it holds for.
@test "tests/run shellcheck waits for the heavy-run lock for three scripts or more, and runs one or two as a test run" {
  local copy=$BATS_TEST_TMPDIR/copy call
  shellcheck_checkout "$copy"
  heavy_logging_stub "$copy"
  echo '# changed' >>"$copy/bin/team-zzdelta"
  TEAM_JOBS=4 run -0 "$copy/tests/run" shellcheck --changed base
  echo '# changed' >>"$copy/bin/team-zzgamma"
  TEAM_JOBS=4 run -0 "$copy/tests/run" shellcheck --changed base
  call="test --label tests/run shellcheck --changed base in ${copy/#"$HOME"/\~} --kind agent-team:shellcheck -- $copy/tests/run shellcheck --changed base"
  assert_equal "$(<"$STUB_CALLS/team-heavy")" "$call"$'\n'"$call"
  rm "$STUB_CALLS/team-heavy"
  echo '# changed' >>"$copy/bin/lib/zzmid.sh"
  TEAM_JOBS=4 run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_equal "$output" $'bin/lib/zzmid.sh\nbin/team-zzdelta\nbin/team-zzgamma'
  TEAM_JOBS=4 run -0 "$copy/tests/run" shellcheck --changed base
  assert_contains "$(<"$STUB_CALLS/team-heavy")" "--kind tests-run-shellcheck --seed-kind tests-run -- $copy/tests/run shellcheck --changed base"
  assert_equal "$(grep -c '^shellcheck 9.9.9' <<<"$output")" 1
  assert_equal "$(wc -l <"$STUB_CALLS/team-heavy")" 1
}

# The kind names the part run, so each is estimated from its own runs, and a part alone is seeded
# from the whole suite's kind. The stub ends as team-heavy does when a run finds no room.
@test "tests/run names a heavy run's kind by its part, and ends with team-heavy's exit 75 and its line" {
  local copy=$BATS_TEST_TMPDIR/copy part
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  rm "$copy/bin/team-heavy"
  ln "$(shared tests-run-no-room <<'SH'
#!/usr/bin/env bash
echo "$*" >>"$STUB_CALLS/team-heavy"
echo 'team-heavy: no room; report paused with this line' >&2
exit 75
SH
)" "$copy/bin/team-heavy"
  run -75 --separate-stderr "$copy/tests/run"
  assert_equal "$stderr" 'team-heavy: no room; report paused with this line'
  for part in shellcheck bats toolkits; do
    run -75 "$copy/tests/run" "$part"
  done
  assert_equal "$(sed 's/^run --label .* --kind /--kind /' "$STUB_CALLS/team-heavy")" "--kind tests-run -- $copy/tests/run
--kind tests-run-shellcheck --seed-kind tests-run -- $copy/tests/run shellcheck
--kind tests-run-bats --seed-kind tests-run -- $copy/tests/run bats
--kind tests-run-toolkits --seed-kind tests-run -- $copy/tests/run toolkits"
}

# A changed script is checked alone, never the script that runs it, committed since the base or in
# the working tree alike, with the scripts printed first and handed to shellcheck -x.
@test "tests/run shellcheck --changed checks only a changed script, printed first, against an explicit base or origin/dev" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  rm "$copy/bin/team-zzalpha"
  printf '#!/usr/bin/env bash\necho alpha again\n' >"$copy/bin/team-zzalpha"
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_equal "$output" bin/team-zzalpha
  [[ ! -e $STUB_CALLS/shellcheck.log ]]
  git -C "${copy:?}" switch -qc work
  git -C "${copy:?}" commit -qam 'change team-zzalpha'
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base
  [[ $(head -n 1 <<<"$output") =~ ^shellcheck\ 9\.9\.9\ --changed\ base:\ 1\ of\ [1-9][0-9]+\ scripts\ picked,\ 0\ reused,\ 1\ checked$ ]]
  assert_equal "$(sed -n 2p <<<"$output")" "  bin/team-zzalpha"
  [[ $(tail -n 1 <<<"$output") =~ ^tests/run\ shellcheck:\ [0-9]+m\ [0-9]+s$ ]]
  assert_equal "$(grep -v '"--version"' "$STUB_CALLS/shellcheck.log")" '["-x","bin/team-zzalpha"]'
  # The base defaults to origin/dev, and a finding fails the run.
  git -C "${copy:?}" update-ref refs/remotes/origin/dev base
  echo 'exit 1' >>"$STUB_FIXTURES/shellcheck.sh"
  run -1 --separate-stderr "$copy/tests/run" shellcheck --changed
  [[ $(head -n 1 <<<"$output") =~ ^shellcheck\ 9\.9\.9\ --changed\ origin/dev:\ 1\ of\ [1-9][0-9]+\ scripts\ picked,\ 0\ reused,\ 1\ checked$ ]]
}

# A changed library is checked where it is read: by each script that sources it, with source or .
# or by a shellcheck directive, and each that sources one of those, never one that only names it.
@test "tests/run shellcheck --changed checks each script that sources a changed library, directly or through another" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  echo 'zzlib() { false; }' >"$copy/bin/lib/zzlib.sh"
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_equal "$output" $'bin/lib/zzlib.sh\nbin/lib/zzmid.sh\nbin/team-zzgamma\ntests/zzlib.bats'
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base
  assert_equal "$(shellcheck_calls)" $'["-x","bin/lib/zzlib.sh"]\n["-x","bin/lib/zzmid.sh"]\n["-x","bin/team-zzgamma"]\n["-x","tests/zzlib.bats"]'
  # The library in the middle reaches only its own sourcers.
  git -C "${copy:?}" checkout -q -- bin/lib/zzlib.sh
  echo '# more' >>"$copy/bin/lib/zzmid.sh"
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_equal "$output" $'bin/lib/zzmid.sh\nbin/team-zzgamma'
  # A changed .shellcheckrc checks every script.
  git -C "${copy:?}" checkout -q -- bin/lib/zzmid.sh
  echo 'disable=SC2016' >"$copy/.shellcheckrc"
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_contains "$output" $'bin/team-zzalpha\nbin/team-zzbeta\nbin/team-zzdelta\nbin/team-zzgamma'
  assert_contains "$output" tests/run
}

# The forms shellcheck -x follows beyond a line's first word: a . after another command, a source
# on a line with an earlier #, and a file under a nested command substitution.
@test "tests/run shellcheck --changed reads a . that is not first on its line, a source after a #, and a nested command substitution" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  printf '%s\n' '#!/usr/bin/env bash' 'dir=$(dirname "$0")' '[[ ! -f $dir/lib/zzlib.sh ]] || . "$dir/lib/zzlib.sh"' >"$copy/bin/team-zzdot"
  printf '%s\n' '#!/usr/bin/env bash' 'if [[ -n ${1:-} ]]; then . "$(dirname "$0")/lib/zzlib.sh"; fi' >"$copy/bin/team-zzthen"
  printf '%s\n' '#!/usr/bin/env bash' 'list=(a b)' 'n=${#list[@]}; source "$(dirname "$0")/lib/zzlib.sh"' >"$copy/bin/team-zzhash"
  printf '%s\n' '#!/usr/bin/env bash' 'source "$(cd "$(dirname "$0")" && pwd)/lib/zzlib.sh"' >"$copy/bin/team-zznested"
  changed_rebase "$copy"
  echo 'zzlib() { false; }' >"$copy/bin/lib/zzlib.sh"
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_equal "$output" $'bin/lib/zzlib.sh\nbin/lib/zzmid.sh\nbin/team-zzdot\nbin/team-zzgamma\nbin/team-zzhash\nbin/team-zznested\nbin/team-zzthen\ntests/zzlib.bats'
}

# A script the reader cannot read fails the run, never a shorter selection.
@test "tests/run shellcheck --changed fails when it cannot read a script's lines" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  [[ $EUID -ne 0 ]] || skip "root reads every file"
  shellcheck_checkout "$copy"
  echo 'zzlib() { false; }' >"$copy/bin/lib/zzlib.sh"
  chmod 000 "$copy/tests/zzlib.bats"
  run -1 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_equal "$output" ""
  assert_contains "$stderr" "run: could not read the paths changed since base"
  chmod 644 "$copy/tests/zzlib.bats"
}

# A deleted path is never handed to shellcheck, which would fail on the missing file, but its
# sourcers are, and so is the new side of a rename.
@test "tests/run shellcheck --changed checks a deleted library's sourcers, never the deleted path, and both sides of a rename by what exists" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  git -C "${copy:?}" switch -qc dropped
  git -C "${copy:?}" rm -q bin/lib/zzlib.sh
  git -C "${copy:?}" commit -qm 'drop zzlib.sh'
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_equal "$output" $'bin/lib/zzmid.sh\nbin/team-zzgamma\ntests/zzlib.bats'
  git -C "${copy:?}" switch -qc renamed base
  git -C "${copy:?}" mv bin/team-zzdelta bin/team-zzomega
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_equal "$output" bin/team-zzomega
  # A deleted script that nothing sources leaves nothing to check.
  git -C "${copy:?}" switch -qfc gone base
  git -C "${copy:?}" rm -q bin/team-zzalpha
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base
  assert_equal "$(head -n 1 <<<"$output")" "shellcheck: no shell script changed since base, so none is checked"
  [[ ! -e $STUB_CALLS/shellcheck.log ]]
}

@test "tests/run shellcheck --changed checks nothing, and says so, when no shell script changed" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base
  assert_equal "$(head -n 1 <<<"$output")" "shellcheck: no shell script changed since base, so none is checked"
  echo 'more' >>"$copy/sops/rules.md"
  echo '{}' >"$copy/bin/lib/zzdata.json"
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base --list
  assert_equal "$output" ""
  run -0 --separate-stderr "$copy/tests/run" shellcheck --changed base
  assert_equal "$(head -n 1 <<<"$output")" "shellcheck: no shell script changed since base, so none is checked"
  [[ $(tail -n 1 <<<"$output") =~ ^tests/run\ shellcheck:\ [0-9]+m\ [0-9]+s$ ]]
  [[ ! -e $STUB_CALLS/shellcheck.log ]]
}

@test "tests/run shellcheck --changed refuses a base that is no commit, any word after --list, and a missing origin/dev, and plain shellcheck any word but --changed" {
  local copy=$BATS_TEST_TMPDIR/copy k
  unset TEAM_HOME
  shellcheck_checkout "$copy"
  for k in '--changed x/y' '--changed --list --list' '--changed base --list x' '--changed base x' '--changed -x' '--list' '--shard 1/3' 'base'; do
    # shellcheck disable=SC2086 # each form splits into its words
    run -2 --separate-stderr "$copy/tests/run" shellcheck $k
  done
  run -2 --separate-stderr "$copy/tests/run" shellcheck --changed x/y
  assert_equal "$stderr" "run: --changed: no commit x/y; usage: tests/run [shellcheck [--changed [<base>] [--list]]|bats [--shard <k>/<n> [--files <file>] [--list]|--changed [<base>] [--list]|--clock-ahead <days> --touched <base> [--shard <k>/<n>] [--list]]|toolkits [--changed [<base>] [--list]]|rust [--changed [<base>] [--list]|--tests]]"
  run -1 --separate-stderr "$copy/tests/run" shellcheck --changed
  assert_equal "$stderr" "run: no origin/dev to compare with in $copy: fetch it, or name a base (tests/run shellcheck --changed <base>)"
  [[ ! -e $STUB_CALLS/shellcheck.log ]]
}

# tests/run in a checkout of its own, whose bats files are quick.bats, timed above what it takes,
# and three that sleep 3 s: slow.bats, timed at 1 s, other.bats, timed only on the other platform,
# and untimed.bats, which the timings lack.
@test "tests/run names each bats file over 1.5 times and TESTS_SLOWER_BY seconds more than its timing on this platform, advising a refresh only of the committed timings, annotated under GitHub Actions, and never fails for it" {
  local copy=$BATS_TEST_TMPDIR/copy name timings slow
  unset TEAM_HOME GITHUB_ACTIONS TESTS_TIMINGS TESTS_SLOWER_BY
  mkdir -p "$copy/tests/vendor"
  copy_bin "$copy/bin"
  link_shared tests-run "$REPO_ROOT/tests/run" "$copy/tests/run"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  link_shared bats-core "$REPO_ROOT/tests/vendor/bats-core" "$copy/tests/vendor/bats-core"
  echo '@test "quick" { true; }' >"$copy/tests/quick.bats"
  for name in slow other untimed; do echo "@test \"$name\" { sleep 3; }" >"$copy/tests/$name.bats"; done
  timings=$'# timings\nfile\tlinux\tmacos\ntests/quick.bats\t600\t600\ntests/slow.bats\t1\t1\n'
  if [[ $(uname -s) == Darwin ]]; then timings+=$'tests/other.bats\t1\t\n'; else timings+=$'tests/other.bats\t\t1\n'; fi
  printf '%s' "$timings" >"$copy/tests/timings.tsv"
  slow='tests/run: tests/slow\.bats took ([3-9]|[1-9][0-9]+)s, 1s in tests/timings\.tsv; find what slowed it, or refresh tests/timings\.tsv with tests/shards update if its seconds are stale'

  # Each line comes after the summary and before the wall time, and only under GitHub Actions as
  # an annotation too.
  TEAM_JOBS=4 TESTS_SLOWER_BY=1 run -0 --separate-stderr "$copy/tests/run" bats --shard 1/1
  assert_contains "$output" "bats: 4 tests passed; 0 of 4 files failed"
  [[ $(sed -n '/^bats: /,$p' <<<"$output" | sed '1d;$d') =~ ^${slow}$ ]] || { echo "not only slow.bats named after the summary" >&2; return 1; }
  [[ $output != *::warning* ]]

  # A failing file fails the run, the warning beside it; TESTS_TIMINGS names the timings file,
  # as CI's shard-plan hands on those of the merge queue's latest successful run that landed.
  mv "$copy/tests/timings.tsv" "$BATS_TEST_TMPDIR/timings.tsv"
  echo '@test "fails" { false; }' >"$copy/tests/fail.bats"
  GITHUB_ACTIONS=true TESTS_TIMINGS=$BATS_TEST_TMPDIR/timings.tsv TEAM_JOBS=5 TESTS_SLOWER_BY=1 \
    run -1 --separate-stderr "$copy/tests/run" bats --shard 1/1
  assert_contains "$output" "bats: 4 tests passed; 1 of 5 files failed"
  slow="tests/run: tests/slow\\.bats took ([3-9]|[1-9][0-9]+)s, 1s in ${BATS_TEST_TMPDIR//./\\.}/timings\\.tsv; find what slowed it"
  [[ $(sed -n '/^bats: /,$p' <<<"$output" | sed '1d;$d') =~ ^${slow}$'\n'::warning\ title=bats\ file\ slower::${slow}$ ]] ||
    { echo "not only slow.bats named and annotated after the summary" >&2; return 1; }

  # The default margin, 60 s, names none of them.
  rm "$copy/tests/fail.bats"
  TEAM_JOBS=4 TESTS_TIMINGS=$BATS_TEST_TMPDIR/timings.tsv run -0 --separate-stderr "$copy/tests/run" bats --shard 1/1
  [[ $output != *"tests/run: tests/"* ]]

  for slow in x -1 1.5 ' 1'; do
    TESTS_SLOWER_BY=$slow run -1 --separate-stderr "$copy/tests/run" bats
    assert_equal "$stderr" "run: TESTS_SLOWER_BY is the seconds a bats file may take over its timing, a whole number, not '$slow'"
  done
}

# tests/run in a checkout of its own with the vendored bats, whose bats files are given in each
# test: limits_checkout <copy>
limits_checkout() {
  mkdir -p "$1/tests/vendor"
  copy_bin "$1/bin"
  link_shared tests-run "$REPO_ROOT/tests/run" "$1/tests/run"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$1/tests/shards"
  link_shared bats-core "$REPO_ROOT/tests/vendor/bats-core" "$1/tests/vendor/bats-core"
  cp "$REPO_ROOT/tests/timings.tsv" "$1/tests/timings.tsv"
}

# TESTS_CHANGED_FILES is the list --changed would give, so a failure it lacks is one --changed would
# have missed. It is a count and no check: the run passes and fails as without it. environ.bats
# prints its environment through a failure, listed so that it gets no line of its own.
@test "tests/run names each failed bats file that TESTS_CHANGED_FILES does not list, annotated under GitHub Actions, and no exit code or test sees it" {
  local copy=$BATS_TEST_TMPDIR/copy list=$BATS_TEST_TMPDIR/changed text
  unset TEAM_HOME GITHUB_ACTIONS TESTS_CHANGED_FILES
  limits_checkout "$copy"
  echo '@test "quick" { true; }' >"$copy/tests/quick.bats"
  echo '@test "missed" { false; }' >"$copy/tests/missed.bats"
  echo '@test "environ" { env | sed "s/^/env: /"; false; }' >"$copy/tests/environ.bats"
  printf 'tests/repo.bats\ntests/environ.bats' >"$list"
  text='tests/missed.bats failed, and --changed would have left it out'

  TEAM_JOBS=3 TESTS_CHANGED_FILES=$list run -1 --separate-stderr "$copy/tests/run" bats
  assert_equal "$(grep 'left it out' <<<"$output")" "$text"
  assert_contains "$output" "bats: 1 tests passed; 2 of 3 files failed"
  assert_contains "$output" "env: TEAM_JOBS=3"
  [[ $output != *"env: TESTS_CHANGED_FILES"* ]]
  GITHUB_ACTIONS=true TESTS_CHANGED_FILES=$list run -1 --separate-stderr "$copy/tests/run" bats --shard 1/1
  assert_equal "$(grep 'left it out' <<<"$output")" "::warning title=bats file left out::$text"

  # A list that cannot be read is one warning, on a run that fails and on one that passes.
  text="tests/run: cannot read TESTS_CHANGED_FILES, $list.none, so no failed file is held to it"
  TESTS_CHANGED_FILES=$list.none run -1 --separate-stderr "$copy/tests/run" bats
  assert_equal "$(grep -E 'TESTS_CHANGED_FILES|left it out' <<<"$output")" "$text"
  rm "$copy/tests/missed.bats" "$copy/tests/environ.bats"
  GITHUB_ACTIONS=true TESTS_CHANGED_FILES=$list.none run -0 --separate-stderr "$copy/tests/run" bats
  assert_equal "$(grep -E 'TESTS_CHANGED_FILES|left it out' <<<"$output")" "::warning title=bats changed list unread::$text"

  # A passing file that is not on the list gets no line, nor does a run without the variable.
  TESTS_CHANGED_FILES=$list run -0 --separate-stderr "$copy/tests/run" bats
  [[ $output != *"left it out"* ]]
  echo '@test "missed" { false; }' >"$copy/tests/missed.bats"
  run -1 --separate-stderr "$copy/tests/run" bats
  [[ $output != *"left it out"* && $output != *TESTS_CHANGED_FILES* ]]
}

@test "tests/run fails a bats test past TESTS_TEST_SECONDS by its name and the limit, and the other tests of its file still run" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME TESTS_TEST_SECONDS TESTS_FILE_MINUTES
  limits_checkout "$copy"
  printf '%s\n' '@test "hangs" { sleep 30; }' '@test "after it" { true; }' >"$copy/tests/hangs.bats"
  echo '@test "quick" { true; }' >"$copy/tests/quick.bats"
  local start=$SECONDS
  TEAM_JOBS=2 TESTS_TEST_SECONDS=2 run -1 --separate-stderr "$copy/tests/run" bats
  ((SECONDS - start < 25))
  assert_contains "$output" "ok tests/quick.bats ("
  assert_equal "$(grep -E '^(not )?ok [0-9]+ ' <<<"$output")" "not ok 1 hangs # timeout after 2s
ok 2 after it"
  [[ $(grep '^not ok tests/hangs.bats' <<<"$output") =~ ^"not ok tests/hangs.bats ("[0-9]+"s)"$ ]]
  assert_contains "$output" "bats: 2 tests passed; 1 of 2 files failed"
  # A failed run removes its directory of the files' output too.
  assert_equal "$(ls -A "$TMPDIR")" ""
}

@test "tests/run stops a bats file still running after TESTS_FILE_MINUTES, printing its output so far and what held it" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME TESTS_TEST_SECONDS TESTS_FILE_MINUTES
  limits_checkout "$copy"
  # A test that passes but leaves a process holding bats' output (fd 3) open, deaf to TERM, so
  # bats never ends after its last test until the limit's TERM ends bats itself.
  # A shell that traps TERM prints bash's job notice ("Terminated" on bash 5.2, with the command
  # on 5.3, and "Terminated: 15" on macOS) when the limit's TERM ends a command it waits on, and
  # bats' per-test countdown (on under tests/run's BATS_TEST_TIMEOUT) is such a shell on the
  # file's output, the likely source of the "Terminated" a loaded CI runner added at random.
  # So the test leaves such a shell too: deaf to TERM itself, while the TERM ends its sleep.
  # Its stderr is fd 11, where bash keeps bats' stderr while the test's output goes to its log.
  # Its notice reaches tests/run's output on most runs, whenever it is written before tests/run
  # reads the file, so the test compares the output with those notices left out.
  printf '%s\n' '@test "first" { true; }' \
    '@test "leaves a process behind" { bash -c '"'"'trap "" TERM; sleep 300'"'"' & bash -c '"'"'trap "" TERM; env --default-signal=TERM sleep 300; true'"'"' 2>&11 & }' \
    >"$copy/tests/held.bats"
  echo '@test "quick" { true; }' >"$copy/tests/quick.bats"
  local start=$SECONDS
  TEAM_JOBS=2 TESTS_FILE_MINUTES=1 run -1 --separate-stderr "$copy/tests/run" bats
  ((SECONDS - start >= 60 && SECONDS - start < 120))
  assert_contains "$output" "ok tests/quick.bats ("
  [[ $(grep '^not ok tests/held.bats' <<<"$output") =~ ^"not ok tests/held.bats ("(6[0-9]|[7-9][0-9]|1[01][0-9])"s): stopped at its 1-minute limit"$ ]]
  assert_equal "$(sed -n '/^--- tests\/held.bats$/,/^bats: /p' <<<"$output" | grep -vE '^Terminated(: 15)?( .*)?$')" "--- tests/held.bats
1..2
ok 1 first
ok 2 leaves a process behind
tests/run: tests/held.bats ran past 1 minute; the test after the last line above was still running, or a process it left held the file's output open
bats: 3 tests passed; 1 of 2 files failed"
}

@test "tests/run's per-test limit never holds a failing test, which ends at once, nor the file's tests after it" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME TESTS_TEST_SECONDS TESTS_FILE_MINUTES
  limits_checkout "$copy"
  # Vendored bats-core 1.14.0 forgot a failing test's countdown (VENDOR.md's patch), so the file
  # waited out the whole limit after it.
  printf '%s\n' '@test "fails" { false; }' '@test "after it" { true; }' >"$copy/tests/fails.bats"
  local start=$SECONDS
  TEAM_JOBS=1 run -1 --separate-stderr "$copy/tests/run" bats
  ((SECONDS - start < 60))
  assert_equal "$(grep -E '^(not )?ok [0-9]+ ' <<<"$output")" "not ok 1 fails
ok 2 after it"
}

# test: copy_run_left <pid file>: the pids, one per line, still running of what a test started
# from the tests of its copy, $BATS_TEST_TMPDIR/copy: this user's processes whose command line
# holds $BATS_TEST_TMPDIR/copy/tests/, and each pid of <pid file> while it is this user's and runs
# a command holding that path or the test's own "sleep 120". Bound by owner and path, as
# tests/bound-kills holds, so a kill of them reaches nothing else.
copy_run_left() {
  local me pid
  me=$(id -u)
  [[ $BATS_TEST_TMPDIR == /*/* ]] || { echo "copy_run_left: $BATS_TEST_TMPDIR is no test's directory" >&2 && return 1; }
  # TESTS goes to awk, not ps: an empty ENVIRON["TESTS"] makes index() match every process, so
  # awk refuses one too.
  ps -U "$me" -o pid=,args= |
    TESTS=$BATS_TEST_TMPDIR/copy/tests/ awk 'ENVIRON["TESTS"] == "" { exit 1 } index($0, ENVIRON["TESTS"]) { print $1 }' || return 1
  [[ -e $1 ]] || return 0
  while read -r pid; do
    [[ $pid =~ ^[0-9]+$ ]] || continue
    ps -o uid=,args= -p "$pid" 2>/dev/null |
      TESTS=$BATS_TEST_TMPDIR/copy/tests/ ME=$me awk -v pid="$pid" '$1 == ENVIRON["ME"] && (index($0, ENVIRON["TESTS"]) || (NF == 3 && $2 " " $3 == "sleep 120")) { print pid }'
  done <"$1"
}

@test "team-heavy stop ends a tests/run bats run's files too, though each runs under timeout in a process group of its own" {
  local copy=$BATS_TEST_TMPDIR/copy run i pid left=''
  unset TEAM_HOME TESTS_TEST_SECONDS TESTS_FILE_MINUTES
  limits_checkout "$copy"
  # With no user manager answering (the sandbox's systemctl), team-heavy runs tests/run in a
  # process group alone and stops only that group, so the stop reaches each file's timeout,
  # which has a group of its own, only through tests/run.
  printf '%s\n' "@test \"sleeps\" { echo \"\$\$\" >\"$BATS_TEST_TMPDIR/pids\"; sleep 120 & echo \"\$!\" >>\"$BATS_TEST_TMPDIR/pids\"; wait \"\$!\"; }" \
    >"$copy/tests/sleeps.bats"
  TEAM_JOBS=1 "$copy/tests/run" bats >"$BATS_TEST_TMPDIR/run.out" 2>&1 3>&- &
  run=$!
  for ((i = 0; i < 300; i++)); do
    [[ ! -e $BATS_TEST_TMPDIR/pids || $(wc -l <"$BATS_TEST_TMPDIR/pids") -lt 2 ]] || break
    sleep 0.1
  done
  [[ $(wc -l <"$BATS_TEST_TMPDIR/pids") -eq 2 ]]
  run -0 "$copy/bin/team-heavy" stop
  assert_contains "$output" "stopped tests/run bats in "
  wait "$run" || true
  # What the stop TERMed may take a moment to be reaped.
  for ((i = 0; i < 50; i++)); do
    left=$(copy_run_left "$BATS_TEST_TMPDIR/pids")
    [[ -n $left ]] || break
    sleep 0.1
  done
  if [[ -n $left ]]; then
    # shellcheck disable=SC2086 # one pid per word
    ps -o pid=,user=,args= -p "${left//$'\n'/,}" >&3 || true
    # A test kills only what it proves its own: never more than the handful this run starts.
    (($(wc -w <<<"$left") <= 20)) || { echo "refusing to kill $(wc -w <<<"$left") processes: $left" >&2 && return 1; }
    # shellcheck disable=SC2086 # one pid per word
    kill $left 2>/dev/null || true
  fi
  assert_equal "$left" ""
}

# A test's cleanup once killed every process of the user's: its awk filter matched every line of
# ps -A, so kill sent TERM to the whole desktop session, twice. A search whose pids a test may kill
# is bound by its owner and the test's own temporary directory, or tests/bound-kills names it.
@test "no test kills the pids of a process search it did not bind by owner and its own temporary directory" {
  run -0 "$REPO_ROOT/tests/bound-kills"
  assert_equal "$output" ""
}

# The first planted test is the cleanup that logged the desktop out, as it stood before its fix,
# and the second that cleanup as first fixed, its filter given to awk, still unbound by owner.
# Each planted @test line is written %test, since bats rewrites an @test line even in a heredoc.
@test "tests/bound-kills names the logout's cleanup before its fix, and each unbound search whose pids may reach a kill, by file, line and the binding it lacks" {
  local logout=$BATS_TEST_TMPDIR/logout.bats forms=$BATS_TEST_TMPDIR/forms.bats
  local tmp="the test's own temporary directory (\$BATS_TEST_TMPDIR or \$BATS_FILE_TMPDIR in a word of its pipeline)"
  local neither="bound by neither its owner (-u or -U) nor $tmp" no_tmp="not bound by $tmp"
  cat >"$logout" <<'LOGOUT'
%test "team-heavy stop ends a tests/run bats run's files too, though each runs under timeout in a process group of its own" {
  local copy=$BATS_TEST_TMPDIR/copy run i pid left=''
  unset TEAM_HOME TESTS_TEST_SECONDS TESTS_FILE_MINUTES
  limits_checkout "$copy"
  printf '%s\n' "@test \"sleeps\" { echo \"\$\$\" >\"$BATS_TEST_TMPDIR/pids\"; sleep 120 & echo \"\$!\" >>\"$BATS_TEST_TMPDIR/pids\"; wait \"\$!\"; }" \
    >"$copy/tests/sleeps.bats"
  TEAM_JOBS=1 "$copy/tests/run" bats >"$BATS_TEST_TMPDIR/run.out" 2>&1 3>&- &
  run=$!
  for ((i = 0; i < 300; i++)); do
    [[ ! -e $BATS_TEST_TMPDIR/pids || $(wc -l <"$BATS_TEST_TMPDIR/pids") -lt 2 ]] || break
    sleep 0.1
  done
  [[ $(wc -l <"$BATS_TEST_TMPDIR/pids") -eq 2 ]]
  run -0 "$copy/bin/team-heavy" stop
  assert_contains "$output" "stopped tests/run bats in "
  wait "$run" || true
  for ((i = 0; i < 50; i++)); do
    left=$(TESTS="$copy/tests/" ps -A -o pid=,args= | awk 'index($0, ENVIRON["TESTS"])')
    [[ -n $left ]] || break
    sleep 0.1
  done
  [[ -z $left ]] || kill $left 2>/dev/null || true
  assert_equal "$left" ""
}

%test "the same cleanup as first fixed, its TESTS given to awk" {
  local copy=$BATS_TEST_TMPDIR/copy left
  left=$(ps -A -o pid=,args= | TESTS="$copy/tests/" awk 'index($0, ENVIRON["TESTS"]) { print $1 }')
  [[ -z $left ]] || kill $left 2>/dev/null || true
}
LOGOUT
  sed -i 's/^%test /@test /' "$logout"
  run -1 "$REPO_ROOT/tests/bound-kills" "$logout"
  assert_equal "$output" "$logout:18: ps -A -o pid=,args=: $neither, and its pids may reach the kill at $logout:22
$logout:28: ps -A -o pid=,args=: $neither, and its pids may reach the kill at $logout:29"

  cat >"$forms" <<'FORMS'
%test "pgrep piped to xargs kill, bound by neither" {
  pgrep -f "$copy/vite" | xargs -r kill
}

%test "a kill of a substituted pgrep, bound by its owner alone" {
  kill $(pgrep -u "$(id -u)" -f vite)
}

%test "pkill, bound by the test's directory alone" {
  pkill -f "$BATS_TEST_TMPDIR/bin/x" 2>/dev/null || true
}

%test "pidof, which takes no owner" {
  kill "$(pidof sleep)"
}

%test "a loop that kills ps -e's pids, behind command -p" {
  command -p ps -e -o pid=,args= | awk '$2 == "sleep" { print $1 }' |
    while read -r pid; do kill -KILL "$pid"; done
}

# A search in a function whose caller kills what it prints.
helper_left() {
  ps -A -o pid=,args= | awk '/x/ { print $1 }'
}

%test "a helper's search, killed by its caller" {
  left=$(helper_left)
  kill $left
}

# A kill in a function that a block holding a search calls.
kill_these() { kill "$@"; }

%test "a search whose block calls a function that kills" {
  kill_these $(pgrep -x sleep)
}

%test "run kill of a searched pid list" {
  left=$(ps -A -o pid=,args= | awk '/x/ { print $1 }'); run kill $left
}

%test "run pkill" {
  run pkill -f vite
}

%test "ps -A beside -U, which lists every user's processes" {
  ps -A -U "$me" -o pid=,args= | TESTS=$BATS_TEST_TMPDIR/x awk 'index($0, ENVIRON["TESTS"]) { print $1 }' | xargs -r kill
}

%test "the test's directory only in a redirect's target" {
  pkill -U "$(id -u)" -f vite 2>>"$BATS_TEST_TMPDIR/err"
}

%test "the test's directory only in a comment" {
  pkill -U "$me" -f vite  # not $BATS_TEST_TMPDIR
}

%test "the test's directory only in another command of the list" {
  pkill -U "$me" -f vite || touch "$BATS_TEST_TMPDIR/none"
}

%test "ps -C beside -U, which adds any user's processes of that name" {
  ps -U "$me" -C sleep -o pid=,args= | TESTS=$BATS_TEST_TMPDIR/x awk 'index($0, ENVIRON["TESTS"]) { print $1 }' | xargs -r kill
}

%test "a long selection with its value after =, and a long value option's = that takes no next word" {
  ps -U "$me" --ppid="$pid" -o pid=,args= | TESTS=$BATS_TEST_TMPDIR/x awk 'index($0, ENVIRON["TESTS"]) { print $1 }' | xargs -r kill
  ps -U "$me" --sort=pid -A -o pid=,args= | TESTS=$BATS_TEST_TMPDIR/x awk 'index($0, ENVIRON["TESTS"]) { print $1 }' | xargs -r kill
}

%test "bound by owner and path, in a word of its pipeline" {
  pkill -U "$(id -u)" -f "$BATS_TEST_TMPDIR/bin/x"
  run -0 pkill -U "$me" -f "$BATS_FILE_TMPDIR/bin/x"
  ps -U "$me" -ww -o pid=,args= e | OWN="BATS_TEST_TMPDIR=$BATS_TEST_TMPDIR" awk 'index($0, ENVIRON["OWN"])' | xargs -r kill
  ps -U "$me" -o pid=,args= | TESTS=$BATS_TEST_TMPDIR/x awk -v me="$(id -u)" 'index($0, ENVIRON["TESTS"]) { print $1 }' | xargs -r kill
  ps -U "$me" -o pid=,args= |  # filter by the test's directory
    TESTS=$BATS_TEST_TMPDIR/x awk 'index($0, ENVIRON["TESTS"]) { print $1 }' | xargs -r kill
  ps -U "$me" -o pid=,args= |
    TESTS=$BATS_FILE_TMPDIR/copy awk 'index($0, ENVIRON["TESTS"]) { print $1 }' | xargs -r kill
}

%test "a ps that names its pids, and a probe that sends nothing" {
  kill $(ps -o pid= -p "$pid")
  kill -0 "$pid"
}

%test "a search that reaches no kill" {
  pgrep -P "$sweep" -x flock >/dev/null
  root=$(ps -A -o pid=,uid= | awk '$2 == 0 { print $1; exit }')
  kill -0 $(pgrep x)
}

%test "text a kill is only in" {
  refuses "pkill -f vite" 'kill $(pgrep -f x)'
  bash -c 'pgrep x | xargs kill'
  # kill $(pgrep x)
  cat <<'SH'
kill $(pgrep x)
SH
  docker ps --quiet | xargs -r docker kill
}
FORMS
  sed -i 's/^%test /@test /' "$forms"
  run -1 "$REPO_ROOT/tests/bound-kills" "$forms"
  assert_equal "$output" "$forms:2: pgrep -f \$copy/vite: $neither, and its pids may reach the kill at $forms:2
$forms:6: pgrep -u \$(id -u) -f vite: $no_tmp, and its pids may reach the kill at $forms:6
$forms:10: pkill -f \$BATS_TEST_TMPDIR/bin/x: not bound by its owner (-u or -U), and its pids may reach the kill at $forms:10
$forms:14: pidof sleep: bound by neither its owner (-u or -U; pidof has none: use pgrep) nor $tmp, and its pids may reach the kill at $forms:14
$forms:18: ps -e -o pid=,args=: $neither, and its pids may reach the kill at $forms:19
$forms:24: ps -A -o pid=,args=: $neither, and its pids may reach the kill at $forms:29
$forms:36: pgrep -x sleep: $neither, and its pids may reach the kill at $forms:33
$forms:40: ps -A -o pid=,args=: $neither, and its pids may reach the kill at $forms:40
$forms:44: pkill -f vite: $neither, and its pids may reach the kill at $forms:44
$forms:48: ps -A -U \$me -o pid=,args=: not bound by its owner (-u or -U, which -A undoes: ps adds the processes it selects, any user's, to the owner's), and its pids may reach the kill at $forms:48
$forms:52: pkill -U \$(id -u) -f vite: $no_tmp, and its pids may reach the kill at $forms:52
$forms:56: pkill -U \$me -f vite: $no_tmp, and its pids may reach the kill at $forms:56
$forms:60: pkill -U \$me -f vite: $no_tmp, and its pids may reach the kill at $forms:60
$forms:64: ps -U \$me -C sleep -o pid=,args=: not bound by its owner (-u or -U, which -C undoes: ps adds the processes it selects, any user's, to the owner's), and its pids may reach the kill at $forms:64
$forms:68: ps -U \$me --ppid=\$pid -o pid=,args=: not bound by its owner (-u or -U, which --ppid=\$pid undoes: ps adds the processes it selects, any user's, to the owner's), and its pids may reach the kill at $forms:68
$forms:69: ps -U \$me --sort=pid -A -o pid=,args=: not bound by its owner (-u or -U, which -A undoes: ps adds the processes it selects, any user's, to the owner's), and its pids may reach the kill at $forms:68"
  # The forms after the first fifteen, bound or reaching no kill, pass alone.
  sed -i '1,70d' "$forms"
  run -0 "$REPO_ROOT/tests/bound-kills" "$forms"
  assert_equal "$output" ""
}

# errexit never ends a shell on a ! command, so "! cmd" mid-test asserts nothing: two of the
# 1Password deny test's were live. tests/bare-negations names each ! command whose status nothing
# reads.
@test "tests/bare-negations finds no ! command errexit ignores" {
  run -0 "$REPO_ROOT/tests/bare-negations"
  assert_equal "$output" ""
}

# The planted file holds each ! command named, then each form left alone: a ! command that is a
# condition, followed by ||, a bats run's argument, a [[ ... ]] word, a find's, in a subshell, in a
# quoted heredoc or a single-quoted string, or the last command or list of a function or a test.
@test "tests/bare-negations names each ! command whose status nothing reads, and leaves each form that reads it" {
  local planted=$BATS_TEST_TMPDIR/planted.bats fix
  fix='errexit ignores a ! command whose status nothing reads, so the test cannot fail on it; write '
  fix+='"! <cmd> || return 1" (saying on stderr what failed), "run ! <cmd>", or make it the block'"'"'s last command'
  cat >"$planted" <<'PLANTED'
! top
%test "named" {
  true
  ! x
  for i in 1; do
    ! x
  done
  y && ! x
  ! x && y
  ! x | grep y
  [[ a ]] && ! x && break
  true
}

%test "allowed" {
  ! x || return 1
  ! x && y || z
  if ! x; then :; fi
  if a && ! x; then :; fi
  while ! x; do :; done
  until ! x; do :; done
  run ! x
  [[ ! -e f && ! -e g ]]
  find . ! -name x
  (cd d && ! x)
  cat <<'DATA'
! x
DATA
  echo '! x'
  true
}

%test "last command" {
  true
  ! x
}

%test "last list" {
  true
  ! x && y
}

last_in_function() {
  true
  x || ! y
}

last_in_if() {
  if a; then
    ! x
  fi
}

one_line() { ! x; }
PLANTED
  sed -i 's/^%test /@test /' "$planted"
  run -1 "$REPO_ROOT/tests/bare-negations" "$planted"
  assert_equal "$output" "$planted:1: ! top: $fix
$planted:4: ! x: $fix
$planted:6: ! x: $fix
$planted:8: ! x: $fix
$planted:9: ! x: $fix
$planted:10: ! x: $fix
$planted:11: ! x: $fix"
  # The forms left alone pass on their own.
  sed -i '1,14d' "$planted"
  run -0 "$REPO_ROOT/tests/bare-negations" "$planted"
  assert_equal "$output" ""
  run -2 --separate-stderr "$REPO_ROOT/tests/bare-negations" --nope
  assert_equal "$stderr" "tests/bare-negations: unknown option --nope
usage: tests/bare-negations [<file>...]"
  run -0 "$REPO_ROOT/tests/bare-negations" --help
  assert_contains "$output" "Names each ! command in the tests' source whose status nothing reads"
}

# A polling loop that never ends hangs a test until its time limit, and a bats run by hand forever:
# tests/bounded-waits names each while or until loop of the tests' source that sleeps with no
# deadline, those in a bash -c string and a stub's quoted heredoc included.
@test "tests/bounded-waits finds no polling loop without a deadline" {
  run -0 "$REPO_ROOT/tests/bounded-waits"
  assert_equal "$output" ""
}

# The planted file holds each form named (every loop sleeps or pauses), then, from bounded(), each
# form left alone.
@test "tests/bounded-waits names each polling loop with no deadline at its own line, and leaves each bounded or unjudged one" {
  local planted=$BATS_TEST_TMPDIR/planted.bash expected='' line kind fix
  fix="loop that sleeps has no deadline, so a wait that never ends hangs until the test's time limit "
  fix+='(none in a bats run by hand); wait with wait_for_condition (tests/helpers/common.bash), which bounds '
  fix+='the wait and fails naming what it waited for, or, where the loop cannot call it, bound it, as '
  fix+='"until <cond> || ((++tries > <n>)); do sleep <s>; done", and fail after it naming what it waited for'
  cat >"$planted" <<'PLANTED'
one_line() { until [[ -e f ]]; do sleep 0.1; done; }
multi_line() {
  while [[ ! -e f ]]; do
    kill -0 "$pid"
    sleep 0.1
  done
}
pause_wait() {
  until [[ -e f ]]; do pause 0.1; done
}
own_comparison() {
  until (( $(wc -l <log) >= 3 )); do sleep 0.1; done
}
wrapped() {
  until [[ -e f ]]; do command sleep 1; done
}
single_quoted() {
  bash -c 'until [[ -e f ]]; do sleep 1; done'
}
double_quoted() {
  sh -c "until [ -e \"\$1\" ]; do sleep 1; done" _ f
}
clustered() {
  bash -ec '
    touch x
    while [[ ! -e f ]]; do sleep 1; done'
  "$BASH" -c 'until [[ -e f ]]; do sleep 1; done'
  "${BASH}" -c 'until [[ -e f ]]; do sleep 1; done'
}
as_an_argument() {
  team-heavy run -- bash -c "$trap"'
    while :; do sleep 0.1; done'
}
stub() {
  cat >"$dir/stub" <<'STUB'
#!/usr/bin/env bash
until [[ -e f ]]; do sleep 1; done
STUB
  cat >"$dir/sh-stub" <<'STUB'
#!/bin/sh
while [ ! -e f ]; do sleep 1; done
STUB
  cat >"$dir/unquoted" <<STUB
#!/usr/bin/env bash
until [[ -e "$dir/f" ]]; do sleep 1; done
STUB
}
nested() {
  while :; do
    until [[ -e f ]]; do sleep 1; done
  done
}
bounded() {
  wait_for_condition 10 "f to appear" test -e f
  until [[ -e f ]] || ((++tries > 100)); do sleep 0.1; done
  while [[ ! -e f ]]; do
    ((tries++ < 100)) || return 1
    sleep 0.1
  done
  while [[ ! -e f ]]; do ((n++)); [[ $n -gt 9 ]] && break; sleep 1; done
  until [[ -e f ]] || ((SECONDS > 30)); do sleep 1; done
  until [[ -e f ]] || [[ $EPOCHSECONDS -ge $end ]]; do sleep 1; done
  until [[ -e f ]] || [ "$n" -ge 5 ] || test "$m" -lt 5; do ((n += 1)); sleep 1; done
  until [[ -e f ]]; do under_seconds 30 "$start"; sleep 1; done
  while [[ ! -e f ]]; do tries=$((tries + 1)); ((tries < 100)) || break; sleep 1; done
  for _ in {1..600}; do [[ -e f ]] && break; sleep 0.1; done
  while read -r line; do echo "$line"; done <log
  until [[ -e f ]]; do echo waiting; done
  bash -c 'until [[ -e f ]] || ((++n > 100)); do sleep 1; done'
  sh -c "until [ -e f ] || [ \$((n += 1)) -gt 100 ]; do sleep 1; done"
  "$BASH" -c 'for _ in {1..9}; do sleep 1; done'
  bash -ec '
    touch x
    until [[ -e f ]] || ((++n > 100)); do sleep 1; done'
  "$BASH" -c 'until [[ -e f ]] || ((++n > 100)); do sleep 1; done'
  "${BASH}" -c 'until [[ -e f ]] || ((++n > 100)); do sleep 1; done'
  until [[ -e f ]] || ((++n > 100)); do pause 0.1; done
  cat >"$dir/data" <<'DATA'
until [[ -e f ]]; do sleep 1; done
DATA
  cat >"$dir/py" <<'PY'
#!/usr/bin/env python3
while True: time.sleep(1)
PY
  while read -r l; do
    waiter() {
      sleep 1
    }
  done
  echo 'until [[ -e f ]]; do sleep 1; done'
  # until [[ -e f ]]; do sleep 1; done
}
PLANTED
  while read -r line kind; do
    expected+="$planted:$line: a $kind $fix"$'\n'
  done <<<"1 until
3 while
9 until
12 until
15 until
18 until
21 until
26 while
27 until
28 until
32 while
37 until
41 while
45 until
49 while
50 until"
  run -1 "$REPO_ROOT/tests/bounded-waits" "$planted"
  assert_equal "$output" "${expected%$'\n'}"
  # The forms left alone pass on their own.
  sed -i "1,$(($(grep -n '^bounded() {' "$planted" | cut -d: -f1) - 1))d" "$planted"
  run -0 "$REPO_ROOT/tests/bounded-waits" "$planted"
  assert_equal "$output" ""
  run -2 --separate-stderr "$REPO_ROOT/tests/bounded-waits" --nope
  assert_equal "$stderr" "tests/bounded-waits: unknown option --nope
usage: tests/bounded-waits [<file>...]"
  run -0 "$REPO_ROOT/tests/bounded-waits" --help
  assert_contains "$output" "Names each while or until loop in the tests' source that polls with sleep or pause"
}

# The base the whole-tree test below judges the change from, in the repository at <dir>. On a merge
# whose second parent is on origin/dev while HEAD is not, a branch that merged dev, the merge base
# with origin/dev: that merge's first parent is the branch's own old tip, from which dev's lines
# would count as the branch's. On any other merge, and on any merge with no origin/dev, HEAD's
# first parent: a pull request's merge commit and a merge queue's trial commit have the pull
# request's head as their second parent and what they merge onto as their first, and a merge that
# is on origin/dev is its own merge base with it, from which nothing would be judged. On no merge,
# the merge base with origin/dev when that resolves. Printed with nothing else, and nothing when no
# base is there: executables_base <dir>
executables_base() {
  local dir=${1:?}
  if git -C "${dir:?}" rev-parse -q --verify 'HEAD^2' >/dev/null; then
    if git -C "${dir:?}" merge-base --is-ancestor HEAD origin/dev 2>/dev/null ||
      ! git -C "${dir:?}" merge-base --is-ancestor 'HEAD^2' origin/dev 2>/dev/null; then
      git -C "${dir:?}" rev-parse 'HEAD^1'
    else
      git -C "${dir:?}" merge-base origin/dev HEAD
    fi
  elif git -C "${dir:?}" rev-parse -q --verify origin/dev >/dev/null; then
    git -C "${dir:?}" merge-base origin/dev HEAD
  fi
}

# A tests' source file from stdin, its "%test" lines turned into bats' @test (which bats would
# rewrite in this file's heredocs): put_test <path>
put_test() {
  mkdir -p "$(dirname "$1")"
  sed 's/^%test /@test /' >"$1"
}

# A repository for the fixtures of tests/test-executables, on dev, whose one commit holds the tests
# the cases change: three counted lines in tests/a.bats, none in tests/b.bats and
# tests/helpers/common.bash, a program (bin/team-x, tests/fixtures/x.sh) and a data file
# (tests/fixtures/data.txt).
executables_fixture() {
  local repo=${1:?} program
  git init -q -b dev "$repo"
  put_test "$repo/tests/a.bats" <<'FIXTURE'
%test "one" {
  chmod +x "$stub"
}

%test "two" {
  chmod +x "$stub"
  chmod +x "$other"
}
FIXTURE
  put_test "$repo/tests/b.bats" <<'FIXTURE'
%test "three" {
  true
}
FIXTURE
  put_test "$repo/tests/helpers/common.bash" <<'FIXTURE'
shared_make() {
  true
}
FIXTURE
  mkdir -p "$repo/tests/fixtures"
  echo data >"$repo/tests/fixtures/data.txt"
  git -C "${repo:?}" add -A
  # The programs go into the index with their mode, so that the fixture writes no executable itself.
  program=$(printf '#!/bin/sh\n' | git -C "${repo:?}" hash-object -w --stdin)
  git -C "${repo:?}" update-index --add --cacheinfo "100755,$program,bin/team-x"
  git -C "${repo:?}" update-index --add --cacheinfo "100755,$program,tests/fixtures/x.sh"
  git -C "${repo:?}" commit -q -m "chore: base"
}

# Back to the fixture's base commit, then what the next lines of the case change: executables_reset
# <repo> <base>
executables_reset() {
  git -C "${1:?}" reset -q --hard "$2"
  git -C "${1:?}" clean -fdq
}

# Commit what <repo> holds as the head and judge it against <base> from inside it, expecting exit
# <status>: executables_judge <repo> <base> <status>
executables_judge() {
  git -C "${1:?}" add -A
  git -C "${1:?}" commit -q -m "chore: head"
  cd "${1:?}" || return 1
  run "-$3" "$REPO_ROOT/tests/test-executables" --base "$2"
}

# A test that writes its own executable makes macOS assess it on its first run, a quarter of a
# second each (tests/README.md, macOS); tests/test-executables holds the count of such lines, which
# only goes down, against the base's tree, and the pre-commit hook against HEAD.
@test "no test makes an executable of its own since the base" {
  local base
  base=$(executables_base "$REPO_ROOT")
  [[ -n $base ]] || skip "HEAD has no second parent and origin/dev is not there: there is no base to judge from"
  cd "$REPO_ROOT"
  run -0 "$REPO_ROOT/tests/test-executables" --base "$base"
  assert_equal "$output" ""
}

@test "the whole-tree test's base is the merge base with origin/dev on a branch that merged dev, HEAD's first parent on any other merge, else the merge base with origin/dev, else none" {
  local repo=$BATS_TEST_TMPDIR/repo base side own merged
  executables_fixture "$repo"
  base=$(git -C "${repo:?}" rev-parse HEAD)
  # A branch, no origin/dev: no base.
  git -C "${repo:?}" checkout -q -b feat
  assert_equal "$(executables_base "$repo")" ""
  # With origin/dev, behind the branch: the merge base.
  git -C "${repo:?}" update-ref refs/remotes/origin/dev "$base"
  echo more >"$repo/more.txt"
  git -C "${repo:?}" add more.txt
  git -C "${repo:?}" commit -q -m "chore: more"
  assert_equal "$(executables_base "$repo")" "$base"
  # With origin/dev moved on, it is still the merge base, not origin/dev's tip.
  git -C "${repo:?}" checkout -q -b moved "$base"
  echo moved >"$repo/moved.txt"
  git -C "${repo:?}" add moved.txt
  git -C "${repo:?}" commit -q -m "chore: moved"
  git -C "${repo:?}" update-ref refs/remotes/origin/dev HEAD
  git -C "${repo:?}" checkout -q feat
  assert_equal "$(executables_base "$repo")" "$base"
  # The branch merges the moved dev: the merge base with origin/dev, dev's tip here, and not the
  # merge's first parent, the branch's own old tip, from which dev's lines would count as its own.
  side=$(git -C "${repo:?}" rev-parse moved)
  own=$(git -C "${repo:?}" rev-parse HEAD)
  git -C "${repo:?}" merge -q --no-ff -m "Merge remote-tracking branch 'origin/dev' into feat" "$side"
  merged=$(git -C "${repo:?}" rev-parse HEAD)
  assert_equal "$(git -C "${repo:?}" rev-parse 'HEAD^1')" "$own"
  assert_equal "$(executables_base "$repo")" "$side"
  # That merge with no origin/dev: its first parent, as any merge's.
  git -C "${repo:?}" update-ref -d refs/remotes/origin/dev
  assert_equal "$(executables_base "$repo")" "$own"
  # That merge once it is on dev itself: its first parent, since it is its own merge base with
  # origin/dev, from which the test would judge nothing.
  git -C "${repo:?}" update-ref refs/remotes/origin/dev "$merged"
  assert_equal "$(executables_base "$repo")" "$own"
  # A merge whose second parent is not on dev, as CI's trial merge has a pull request's head: its
  # first parent, which is not the merge base with origin/dev here, since that is dev's tip.
  git -C "${repo:?}" update-ref refs/remotes/origin/dev "$side"
  git -C "${repo:?}" checkout -q -b pull "$base"
  echo pull >"$repo/pull.txt"
  git -C "${repo:?}" add pull.txt
  git -C "${repo:?}" commit -q -m "chore: pull"
  git -C "${repo:?}" checkout -q feat
  git -C "${repo:?}" merge -q --no-ff -m "Merge pull request #1" pull
  assert_equal "$(git -C "${repo:?}" merge-base origin/dev HEAD)" "$side"
  assert_equal "$(executables_base "$repo")" "$merged"
}

# test-shards' checkout is a shallow one, deep enough for HEAD^1, which the whole-tree test above
# reads its base from, on a pull request's merge commit and on a merge queue's trial commit. A run
# by hand checks out a branch's own head, which may be a merge of dev: its base is then the merge
# base with origin/dev, so there the checkout holds all of history.
@test "CI's test-shards job checks out two commits, or all of history by hand, so the whole-tree executables test has its base" {
  local block
  block=$(sed -n '/^jobs:$/,$p' "$REPO_ROOT/.github/workflows/ci.yml" | sed -n '/^  test-shards:$/,/^  [a-z_-]*:$/p' | grep -v '^ *#')
  [[ -n $block ]] || { echo "ci.yml has no test-shards job" >&2; return 1; }
  grep -qx '      - uses: actions/checkout@[0-9a-f]\{40\} # v[0-9.]*' <<<"$block"
  # '0' is a string, since the number is false to the expression and would give the 2.
  grep -qxF "          fetch-depth: \${{ github.event_name == 'workflow_dispatch' && '0' || '2' }}" <<<"$block"
  [[ $(grep -c 'fetch-depth' <<<"$block") == 1 ]]
}

@test "tests/test-executables names each line a change adds that makes an executable, and passes a move, a rename and a removal" {
  local repo=$BATS_TEST_TMPDIR/repo base fix
  fix='a test makes its own executable, which macOS assesses on its first run (tests/README.md, macOS); link a shared one (shared, stub_command or copy_bin in tests/helpers/common.bash)'
  executables_fixture "$repo"
  base=$(git -C "${repo:?}" rev-parse HEAD)

  # A new test with a chmod +x is refused at its line.
  put_test "$repo/tests/a.bats" <<'FIXTURE'
%test "one" {
  chmod +x "$stub"
}

%test "two" {
  chmod +x "$stub"
  chmod +x "$other"
}

%test "four" {
  chmod +x "$stub"
}
FIXTURE
  executables_judge "$repo" "$base" 1
  assert_equal "$output" "tests/a.bats:11: chmod: $fix"

  # A removal passes.
  executables_reset "$repo" "$base"
  sed -i '7d' "$repo/tests/a.bats"
  executables_judge "$repo" "$base" 0
  assert_equal "$output" ""

  # A renamed file passes, with no line of it added.
  executables_reset "$repo" "$base"
  git -C "${repo:?}" mv tests/a.bats tests/c.bats
  executables_judge "$repo" "$base" 0
  assert_equal "$output" ""

  # A whole test moved to another file passes, its name unchanged.
  executables_reset "$repo" "$base"
  sed -i '4,8d' "$repo/tests/a.bats"
  put_test "$repo/tests/b.bats" <<'FIXTURE'
%test "three" {
  true
}

%test "two" {
  chmod +x "$stub"
  chmod +x "$other"
}
FIXTURE
  executables_judge "$repo" "$base" 0
  assert_equal "$output" ""

  # A line moved to another test is refused, in the same file.
  executables_reset "$repo" "$base"
  put_test "$repo/tests/a.bats" <<'FIXTURE'
%test "one" {
  chmod +x "$stub"
  chmod +x "$other"
}

%test "two" {
  chmod +x "$stub"
}
FIXTURE
  executables_judge "$repo" "$base" 1
  assert_equal "$output" "tests/a.bats:3: chmod: $fix"

  # A removed line answered by a different one is a swap: the new one is refused.
  executables_reset "$repo" "$base"
  sed -i '7s/.*/  chmod 755 "$other"/' "$repo/tests/a.bats"
  executables_judge "$repo" "$base" 1
  assert_equal "$output" "tests/a.bats:7: chmod: $fix"

  # No comment lets a line past.
  executables_reset "$repo" "$base"
  sed -i '2a\  chmod +x "$third" # own executable: the test needs one' "$repo/tests/a.bats"
  executables_judge "$repo" "$base" 1
  assert_equal "$output" "tests/a.bats:3: chmod: $fix"

  # The exceptions list's own line passes, in its own file alone.
  executables_reset "$repo" "$base"
  put_test "$repo/tests/helpers/common.bash" <<'FIXTURE'
shared_make() {
  if (($# > 1)); then cp -R "$2" "$new/it"; else cat >"$new/it" && chmod +x "$new/it"; fi
}
FIXTURE
  executables_judge "$repo" "$base" 0
  assert_equal "$output" ""
  executables_reset "$repo" "$base"
  put_test "$repo/tests/helpers/other.bash" <<'FIXTURE'
shared_make() {
  if (($# > 1)); then cp -R "$2" "$new/it"; else cat >"$new/it" && chmod +x "$new/it"; fi
}
FIXTURE
  executables_judge "$repo" "$base" 1
  assert_equal "$output" "tests/helpers/other.bash:2: chmod: $fix"
}

@test "tests/test-executables reads a heredoc line that looks like a diff header as a line, never as a file's path" {
  local repo=$BATS_TEST_TMPDIR/repo base fix
  fix='a test makes its own executable, which macOS assesses on its first run (tests/README.md, macOS); link a shared one (shared, stub_command or copy_bin in tests/helpers/common.bash)'
  executables_fixture "$repo"
  base=$(git -C "${repo:?}" rev-parse HEAD)
  # An added line starting "++ " shows as "+++ ", and does not hide the chmod line below it.
  {
    cat "$repo/tests/a.bats"
    sed 's/^%test /@test /' <<'FIXTURE'

%test "four" {
  cat <<'HEREDOC' >"$f"
++ x
HEREDOC
  chmod +x "$d/x"
}
FIXTURE
  } >"$BATS_TEST_TMPDIR/a.bats"
  mv "$BATS_TEST_TMPDIR/a.bats" "$repo/tests/a.bats"
  executables_judge "$repo" "$base" 1
  assert_equal "$output" "tests/a.bats:14: chmod: $fix"
  # A removed line starting "-- " shows as "--- ", and does not break the moved test's old path.
  executables_reset "$repo" "$base"
  {
    cat "$repo/tests/a.bats"
    sed 's/^%test /@test /' <<'FIXTURE'

%test "four" {
  cat <<'HEREDOC' >"$f"
-- x
HEREDOC
}
FIXTURE
  } >"$BATS_TEST_TMPDIR/a.bats"
  mv "$BATS_TEST_TMPDIR/a.bats" "$repo/tests/a.bats"
  git -C "${repo:?}" add -A
  git -C "${repo:?}" commit -q -m "chore: a heredoc line"
  base=$(git -C "${repo:?}" rev-parse HEAD)
  put_test "$repo/tests/a.bats" <<'FIXTURE'
%test "one" {
  chmod +x "$stub"
}

%test "four" {
  cat <<'HEREDOC' >"$f"
HEREDOC
}
FIXTURE
  put_test "$repo/tests/b.bats" <<'FIXTURE'
%test "three" {
  true
}

%test "two" {
  chmod +x "$stub"
  chmod +x "$other"
}
FIXTURE
  executables_judge "$repo" "$base" 0
  assert_equal "$output" ""
}

@test "tests/test-executables counts chmod, install, cp of a program and a write into stubs or bin, and never a link or a data file" {
  local repo=$BATS_TEST_TMPDIR/repo base fix
  fix='a test makes its own executable, which macOS assesses on its first run (tests/README.md, macOS); link a shared one (shared, stub_command or copy_bin in tests/helpers/common.bash)'
  executables_fixture "$repo"
  base=$(git -C "${repo:?}" rev-parse HEAD)
  put_test "$repo/tests/b.bats" <<'FIXTURE'
%test "three" {
  true
}

%test "five" {
  chmod 644 "$f"
  chmod 0644 "$f"
  chmod a-w "$f"
  chmod -R u+w "$d"
  install -d "$d"
  install -m 644 a b
  ln -s "$(command -v jq)" "$d/jq"
  printf x >"$d/bin/lib/z.json"
  printf x >"$d/data/x"
  cp "$REPO_ROOT/tests/fixtures/data.txt" "$d/"
  cp "$f" "$d/"
  echo "chmod +x f" '# chmod +x f'
}
FIXTURE
  executables_judge "$repo" "$base" 0
  assert_equal "$output" ""
  executables_reset "$repo" "$base"
  put_test "$repo/tests/b.bats" <<'FIXTURE'
%test "three" {
  true
}

%test "six" {
  chmod 0755 "$f"
  chmod u+x "$f"
  chmod a=rwx "$f"
  chmod +X "$f"
  install -m 755 a b
  install a b
  install --mode=0750 a b
  cp "$(command -v sleep)" "$d/sleep"
  cp "$REPO_ROOT/bin/team-x" "$d/"
  cp "$BATS_TEST_DIRNAME/fixtures/x.sh" "$d/"
  printf 'x\n' >"$d/stubs/x"
  printf 'y\n' >>"$d/bin/y"
  echo z | tee "$d/stubs/z"
  find . | xargs chmod +x
  command cp -a "$REPO_ROOT/tests/fixtures/x.sh" "$d/"
  cat >"$d/stubs/w" <<'SH'
echo hi
SH
}
FIXTURE
  executables_judge "$repo" "$base" 1
  assert_equal "$output" "tests/b.bats:6: chmod: $fix
tests/b.bats:7: chmod: $fix
tests/b.bats:8: chmod: $fix
tests/b.bats:9: chmod: $fix
tests/b.bats:10: install: $fix
tests/b.bats:11: install: $fix
tests/b.bats:12: install: $fix
tests/b.bats:13: cp: $fix
tests/b.bats:14: cp: $fix
tests/b.bats:15: cp: $fix
tests/b.bats:16: >: $fix
tests/b.bats:17: >>: $fix
tests/b.bats:18: tee: $fix
tests/b.bats:19: chmod: $fix
tests/b.bats:20: cp: $fix
tests/b.bats:21: >: $fix"
}

@test "tests/test-executables --staged judges a merge under way against the other parent, so what dev brings in is not the branch's" {
  local repo=$BATS_TEST_TMPDIR/repo base fix
  fix='a test makes its own executable, which macOS assesses on its first run (tests/README.md, macOS); link a shared one (shared, stub_command or copy_bin in tests/helpers/common.bash)'
  executables_fixture "$repo"
  base=$(git -C "${repo:?}" rev-parse HEAD)
  git -C "${repo:?}" checkout -q -b branch
  # dev gains a line that makes an executable; the branch gains none.
  git -C "${repo:?}" checkout -q -b side "$base"
  put_test "$repo/tests/s.bats" <<'FIXTURE'
%test "side" {
  chmod +x "$stub"
}
FIXTURE
  git -C "${repo:?}" add -A
  git -C "${repo:?}" commit -q -m "chore: side"
  git -C "${repo:?}" checkout -q branch
  echo x >"$repo/other.txt"
  git -C "${repo:?}" add -A
  git -C "${repo:?}" commit -q -m "chore: branch"
  git -C "${repo:?}" merge -q --no-commit --no-ff side
  cd "$repo"
  run -0 "$REPO_ROOT/tests/test-executables" --staged
  assert_equal "$output" ""
  # A line the branch itself adds, in the same merge, is still refused.
  put_test "$repo/tests/b.bats" <<'FIXTURE'
%test "three" {
  chmod +x "$stub"
}
FIXTURE
  git -C "${repo:?}" add tests/b.bats
  run -1 "$REPO_ROOT/tests/test-executables" --staged
  assert_equal "$output" "tests/b.bats:2: chmod: $fix"
}

@test "tests/test-executables --staged judges the index against HEAD, --list names every counted line, and each ends with its own exit status" {
  local repo=$BATS_TEST_TMPDIR/repo base fix
  fix='a test makes its own executable, which macOS assesses on its first run (tests/README.md, macOS); link a shared one (shared, stub_command or copy_bin in tests/helpers/common.bash)'
  executables_fixture "$repo"
  base=$(git -C "${repo:?}" rev-parse HEAD)
  cd "$repo"
  run -0 "$REPO_ROOT/tests/test-executables" --staged
  assert_equal "$output" ""
  # A staged addition is refused, whatever the working tree holds.
  put_test "$repo/tests/b.bats" <<'FIXTURE'
%test "three" {
  chmod +x "$stub"
}
FIXTURE
  git -C "${repo:?}" add tests/b.bats
  git -C "${repo:?}" checkout -q -- tests/b.bats
  run -1 "$REPO_ROOT/tests/test-executables" --staged
  assert_equal "$output" "tests/b.bats:2: chmod: $fix"
  # A staged rename is accepted.
  executables_reset "$repo" "$base"
  git -C "${repo:?}" mv tests/a.bats tests/c.bats
  run -0 "$REPO_ROOT/tests/test-executables" --staged
  assert_equal "$output" ""
  # Every counted line, whole or in the files named.
  run -0 "$REPO_ROOT/tests/test-executables" --list
  assert_equal "$output" "tests/c.bats:2: chmod
tests/c.bats:6: chmod
tests/c.bats:7: chmod"
  run -0 "$REPO_ROOT/tests/test-executables" --list tests/c.bats
  assert_equal "$output" "tests/c.bats:2: chmod
tests/c.bats:6: chmod
tests/c.bats:7: chmod"
  run -0 "$REPO_ROOT/tests/test-executables" --list tests/b.bats
  assert_equal "$output" ""
  # An unknown revision is a failure of the check, never a pass.
  run -2 --separate-stderr "$REPO_ROOT/tests/test-executables" --base no-such-rev
  assert_equal "$stderr" "tests/test-executables: cannot resolve the base no-such-rev"
  assert_equal "$output" ""
  run -2 --separate-stderr "$REPO_ROOT/tests/test-executables" --nope
  assert_equal "$stderr" "tests/test-executables: unknown option --nope
usage: tests/test-executables --base <rev> | --staged | --list [<file>...]"
  run -2 --separate-stderr "$REPO_ROOT/tests/test-executables"
  assert_equal "$stderr" "tests/test-executables: expected --base <rev>, --staged or --list
usage: tests/test-executables --base <rev> | --staged | --list [<file>...]"
  run -0 "$REPO_ROOT/tests/test-executables" --help
  assert_contains "$output" "Holds the tests' count of executables they write themselves, which only goes down"
}

# The sleeps leave bats' output (fd 3) closed and are killed before any assertion, so a failing
# own_pids ends the test at once instead of holding the file's run open for their five minutes.
@test "own_pids names the processes this test started, but not this shell, another test's or one whose environment was emptied" {
  local own other bare sleep
  sleep=$(command -v sleep)
  "$sleep" 300 3>&- &
  own=$!
  BATS_TEST_TMPDIR=$BATS_TEST_TMPDIR-other "$sleep" 300 3>&- &
  other=$!
  env -i "$sleep" 300 3>&- &
  bare=$!
  run own_pids
  kill "$own" "$other" "$bare"
  assert_equal "$status" 0
  assert_equal "$(grep -cxE "$own|$other|$bare|$$" <<<"$output")" 1
  grep -qx "$own" <<<"$output"
}

# bats runs a test's time limit countdown as a background job of the test's own shell, so a bare
# wait there waits out the limit too: a test waits on the processes it started, by their ids.
@test "no test file runs a bare wait, which would wait for bats' own time limit countdown" {
  local found
  found=$(cd "$REPO_ROOT" && grep -nE '^[[:space:]]+wait([[:space:]]+-[nf])*([[:space:]]*($|[;&|)}])|[[:space:]]+[0-9]?>)' \
    tests/*.bats tests/helpers/*.bash) || (($? == 1))
  assert_equal "$found" ""
}

# Each line of bin/ and tests/ under <root> that waits by a read with a time limit on a process
# substitution opened for reading and writing, as <file>:<line>:<text>: timed_read_waits <root>
timed_read_waits() {
  (cd "$1" && grep -rnE --exclude-dir=vendor --exclude-dir=node_modules \
    '(^|[^[:alnum:]_])read[[:space:]]+([^;|&]*[[:space:]])?-[[:alpha:]]*t[^;|&]*<>[[:space:]]*<\(' bin tests) || (($? == 1))
}

# macOS refuses to open a process substitution for writing, so such a read fails at once there and
# the loop around it spins: a script or a test waits with sleep, a test's stub by PAUSE_SLEEP's.
@test "no script or test waits by a timed read on a process substitution, which fails at once on macOS" {
  assert_equal "$(timed_read_waits "$REPO_ROOT")" ""
  # Each spelling of the wait is named, and a timed read of anything else is not. The planted
  # lines are put together here, so that none of them is a line of this file.
  local root=$BATS_TEST_TMPDIR/planted substitution='<> <(:)'
  mkdir -p "$root/bin" "$root/tests"
  printf '%s\n' "read -r -t 0.1 $substitution || true" "  while ! read -rt \"\$seconds\" ${substitution/ /}; do :; done" \
    'read -r -t 1 line <"$fifo"' "exec 3$substitution" >"$root/bin/team-waits"
  echo "  IFS= read -t 5 -r _ $substitution" >"$root/tests/waits.bats"
  run -0 timed_read_waits "$root"
  assert_equal "$(cut -d: -f1,2 <<<"$output" | LC_ALL=C sort)" $'bin/team-waits:1\nbin/team-waits:2\ntests/waits.bats:1'
}

# The lines of the files that define a teardown_file, as grep names them: teardown_file_lines
# <file>...
# A definition begins a command, at its line's start or after another command on it: the word
# function and the name, whatever follows, or the name and its parentheses.
teardown_file_lines() {
  local begins='(^|[;&|{()]|(^|[[:space:]])(then|do|else))[[:space:]]*'
  local defines='(function[[:space:]]+teardown_file($|[^[:alnum:]_])|teardown_file[[:space:]]*\([[:space:]]*\))'
  grep -HnE "$begins$defines" "$@" || (($? == 1))
}

# bats runs one teardown_file a file, the last defined, and tests/helpers/leftovers.bash's ends what
# the file's tests left running.
@test "no bats file or helper defines a teardown_file of its own, which would replace the one that ends what its tests left running" {
  local found
  found=$(cd "$REPO_ROOT" && teardown_file_lines tests/*.bats tests/helpers/*.bash)
  assert_equal "${found%%:*}" tests/helpers/leftovers.bash
  assert_equal "$(wc -l <<<"$found")" 1
}

# The name is a variable so that no line here is itself a definition.
@test "each way bash defines a teardown_file is found, and a line that only names it is not" {
  local name=teardown_file file=$BATS_TEST_TMPDIR/forms
  printf '%s\n' \
    "$name() {" \
    "  $name () { :; }" \
    "$name( ) { :; }" \
    "function $name {" \
    "function $name() { :; }" \
    "function $name" \
    "true; $name() { :; }" \
    "true && function $name { :; }" \
    "if true; then $name() { :; }; fi" >"$file"
  assert_equal "$(teardown_file_lines "$file" | cut -d: -f2 | tr '\n' ' ')" "1 2 3 4 5 6 7 8 9 "
  printf '%s\n' \
    "# the $name of every bats file" \
    "  assert_contains \"\$output\" \"not ok 3 $name failed\"" \
    "my_$name() { :; }" \
    "function ${name}s { :; }" >"$file"
  assert_equal "$(teardown_file_lines "$file")" ""
}

# A file that loads it only inside setup defines the teardown_file in its tests' shells, never in
# the one that runs it.
@test "every bats file loads helpers/common at its top level, which gives it the teardown_file that ends what its tests left running" {
  local file missing=()
  for file in "$REPO_ROOT"/tests/*.bats; do
    grep -qx 'load helpers/common' "$file" || missing+=("${file#"$REPO_ROOT/"}")
  done
  assert_equal "${missing[*]}" ""
}

# The clock seams a script of bin/ reads, an instant's TEAM_<name>_NOW or a day's TEAM_<name>_TODAY,
# one per line, each once: clock_seams <directory>
clock_seams() {
  grep -rhoE 'TEAM_[A-Z0-9_]+_(NOW|TODAY)' "$1" | LC_ALL=C sort -u
}

# The clock seams of <directory> that sandbox, as this test's setup ran it, does not export, one
# per line: unpinned_seams <directory>
unpinned_seams() {
  local seam
  while IFS= read -r seam; do
    [[ -n $seam ]] || continue
    [[ $(declare -p "$seam" 2>/dev/null) == 'declare -x '* ]] || echo "$seam"
  done < <(clock_seams "$1")
}

# A fixture date that the code under test compares with today passes until its day comes, then
# fails on the base branch and every branch caught up with it at once: sandbox pins each
# TEAM_*_NOW and TEAM_*_TODAY seam.
@test "sandbox exports every TEAM_*_NOW and TEAM_*_TODAY clock seam a script of bin/ reads, and a seam it does not is named" {
  local seams
  seams=$(clock_seams "$REPO_ROOT/bin")
  [[ $seams == *TEAM_CURRENT_NOW* && $seams == *TEAM_SWEEP_NOW* && $seams == *TEAM_COMPACT_HOLD_NOW* ]]
  assert_equal "$(unpinned_seams "$REPO_ROOT/bin")" ""
  # A new seam that sandbox does not export, and one it no longer exports, are each named.
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cp "$REPO_ROOT/bin/team-current" "$BATS_TEST_TMPDIR/bin/"
  echo 'now=${TEAM_LATER_NOW:-$(date +%s)}' >"$BATS_TEST_TMPDIR/bin/team-later"
  echo 'day=${TEAM_LATER_TODAY:-$(date -u +%F)}' >>"$BATS_TEST_TMPDIR/bin/team-later"
  unset TEAM_CURRENT_NOW
  assert_equal "$(unpinned_seams "$BATS_TEST_TMPDIR/bin")" $'TEAM_CURRENT_NOW\nTEAM_LATER_NOW\nTEAM_LATER_TODAY'
}

# The shell code the library's EXIT trap holds: each script, sourced file (.sh) and doctor check
# of bin/, and each tracked script or .sh file elsewhere with a line that sources the library
# (team.sh or temp-files.sh), as tests/run, tests/shards and servers/install do; never the vendored
# code, nor a bats file or helper, which run under bats' own EXIT trap.
library_shell_files() {
  local file line
  while IFS= read -r file; do
    [[ $file != bin/lib/vendor/* && $file != tests/vendor/* && -f $file ]] || continue
    [[ $file == *.sh ]] || { IFS= read -r line <"$file" && [[ $line == '#!'*bash* ]]; } || continue
    [[ $file == bin/* ]] || grep -qE '^[^#]*source .*/(team|temp-files)\.sh"' "$file" || continue
    echo "$file"
  done < <(git -C "${REPO_ROOT:?}" ls-files)
}

# Each line of <file>... that runs a bare mktemp, as <file>:<line>: a bare mktemp: <text>: mktemp
# as a command word, at the line's start or after $(, a backtick, ;, &, |, ( or {, past
# assignments, command, builtin, env, exec, time, !, then, do and else; never in a line that is a
# comment, nor in a case pattern that names it (scratch-only-edits' reader of other commands:
# "mktemp)", or "a | mktemp |" with no $( before it): bare_mktemps <file>...
bare_mktemps() {
  awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*([A-Za-z0-9_.*-]+[[:space:]]*\|[[:space:]]*)*mktemp[[:space:]]*[|)]/ { next }
    /(^|[;&|({`]|\$\()[[:space:]]*(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|command|builtin|env|exec|time|!|then|do|else)[[:space:]]+)*mktemp([[:space:];&|)`]|$)/ {
      print FILENAME ":" FNR ": a bare mktemp: " $0
    }
  ' "$@"
}

# bin/lib/temp-files.sh owns the one EXIT trap of every shell that sources it, which removes the
# files team_mktemp made, so a file made with a bare mktemp, or an EXIT trap set after the
# library (or temp-files.sh) is sourced, would leave a file when a signal ends the script.
@test "every script under bin/ and every one that sources the library makes its temporary files with team_mktemp and sets its exit action with team_exit_trap" {
  local file upto found files
  cd "$REPO_ROOT"
  # An EXIT trap before the line that sources the library is the one it takes as the exit action.
  # bin/lib/guard.sh's trap is such a one, since bin/lib/team.sh sources it before temp-files.sh,
  # so the walk skips its trap check, but not its bare mktemp check.
  found=$(while IFS= read -r file; do
    [[ $file != bin/lib/temp-files.sh ]] || continue
    bare_mktemps "$file"
    [[ $file != bin/lib/guard.sh ]] || continue
    upto=$(grep -nE '^[^#]*source .*/(team|temp-files)\.sh"' "$file" | head -n 1 | cut -d: -f1)
    awk -v file="$file" -v upto="${upto:-0}" '
      /^[[:space:]]*#/ { next }
      FNR > upto && /(^|[;&|({[:space:]])trap( [^#]*)? (EXIT|0)([;)[:space:]]|$)/ { print file ":" FNR ": an EXIT trap: " $0 }
    ' "$file"
  done < <(library_shell_files))
  assert_equal "$found" ""
  (($(grep -n '^[^#]*source .*/guard\.sh"' bin/lib/team.sh | cut -d: -f1) < $(grep -n '^[^#]*source .*/temp-files\.sh"' bin/lib/team.sh | cut -d: -f1)))
  # The walk reads the scripts it holds to, and none that never sources the library outside bin/.
  files=$(library_shell_files)
  grep -qx bin/team-merge <<<"$files"
  grep -qx bin/lib/threads.sh <<<"$files"
  grep -qx tests/run <<<"$files"
  grep -qx tests/shards <<<"$files"
  grep -qx servers/install <<<"$files"
  assert_equal "$(grep -E '^tests/merge-queue-drill$|\.(bats|bash)$' <<<"$files")" ""
}

@test "the bare-mktemp check finds mktemp as a command word in each form a script may run it, and leaves a name, a text and a case pattern" {
  local planted=$BATS_TEST_TMPDIR/planted.sh
  cat >"$planted" <<'PLANTED'
a=$(mktemp)
a=$( mktemp -d)
a=$(command mktemp)
a=$(TMPDIR=/x mktemp)
a=`mktemp`
mktemp >"$f"
  mktemp -d "$d/x.XXXXXX"
true && mktemp
false || mktemp
x; mktemp
if true; then mktemp; fi
for i in 1; do mktemp; done
(mktemp)
{ mktemp; }
env TMPDIR=/x mktemp
a=$(team_mktemp)
a=$(team_mktemp -d)
# mktemp in a comment
echo "made with mktemp -d"
echo 'mktemp'
x=mktemp.out
f() { :; } # then mktemp
     cd | pushd | tee | mktemp | basename | \
     mktemp) MK[e]=1 ;;
PLANTED
  run bare_mktemps "$planted"
  assert_equal "$(cut -d: -f2 <<<"$output" | paste -sd ' ')" "1 2 3 4 5 6 7 8 9 10 11 12 13 14 15"
}

# T281: a test's git -C "$TEAM_HOME" with TEAM_HOME empty ran in the code checkout and switched its
# branch; ${TEAM_HOME:?} stops the line instead.
@test "no test runs git or rm -r on an unguarded path variable" {
  run -0 "$REPO_ROOT/tests/guard-paths" --check
  assert_equal "$output" ""
  # One form it cannot read that a test has held: a quoted bash -c body's git on the team home.
  # This file is left out, since it writes that form into its fixtures.
  run grep -rnF --include='*.bats' --include='*.bash' --exclude=repo.bats --exclude-dir=vendor \
    'git -C "$TEAM_HOME"' "$REPO_ROOT/tests"
  [[ -z $output ]] || echo 'write each of these as git -C "${TEAM_HOME:?}"' >&2
  assert_equal "$output" ""
  assert_equal "$status" 1
}

# The planted file holds each form unguarded, then what the check leaves alone, then two forms only
# a hand can rewrite; the guarded file is the planted one as the rewrite leaves it.
@test "tests/guard-paths names each unguarded form, rewrites it to the guarded form, and leaves a hand form and unexpanded text alone" {
  local planted=$BATS_TEST_TMPDIR/planted.bats guarded=$BATS_TEST_TMPDIR/guarded.bats i
  cat >"$planted" <<'PLANTED'
git -C "$TEAM_HOME" status
git -C $wt log
git --git-dir "$mirror" rev-parse HEAD
git --git-dir="${mirror}" rev-parse HEAD
git --work-tree "$wt/sub" status
git -c x.y=z --work-tree=$1 status
x=$(git -C "${slots[1]}" rev-parse HEAD)
rm -rf "$scratch"
rm -r -f "$wt/x" "$other"
rm --recursive "$dir"
cd "$wt" && git status
"$real_git" -C "$TEAM_HOME" log
done < <(git -C "$root" ls-files)
echo 'git -C "$TEAM_HOME" status'
cat <<'SH'
rm -rf "$x"
SH
cat <<SH
git -C \$wt status
SH
git -C "$(pwd)" status
rm -f "$file"
cd "$wt" && ls
# git -C "$TEAM_HOME" status
tar -C "$dir" -xf a.tar
git -C "${TEAM_HOME:?}/sub" status
git -C "${x%/*}" status
rm -rf "${x:-}"
PLANTED
  cat >"$guarded" <<'GUARDED'
git -C "${TEAM_HOME:?}" status
git -C ${wt:?} log
git --git-dir "${mirror:?}" rev-parse HEAD
git --git-dir="${mirror:?}" rev-parse HEAD
git --work-tree "${wt:?}/sub" status
git -c x.y=z --work-tree=${1:?} status
x=$(git -C "${slots[1]:?}" rev-parse HEAD)
rm -rf "${scratch:?}"
rm -r -f "${wt:?}/x" "${other:?}"
rm --recursive "${dir:?}"
cd "${wt:?}" && git status
"$real_git" -C "${TEAM_HOME:?}" log
done < <(git -C "${root:?}" ls-files)
echo 'git -C "$TEAM_HOME" status'
cat <<'SH'
rm -rf "$x"
SH
cat <<SH
git -C \$wt status
SH
git -C "$(pwd)" status
rm -f "$file"
cd "$wt" && ls
# git -C "$TEAM_HOME" status
tar -C "$dir" -xf a.tar
git -C "${TEAM_HOME:?}/sub" status
git -C "${x%/*}" status
rm -rf "${x:-}"
GUARDED
  run -1 "$REPO_ROOT/tests/guard-paths" --check "$planted"
  local expected=()
  for i in {1..13} 27 28; do expected+=("$planted:$i: $(sed -n "${i}p" "$planted")"); done
  assert_equal "$output" "$(printf '%s\n' "${expected[@]}")"
  run -1 --separate-stderr "$REPO_ROOT/tests/guard-paths" "$planted"
  assert_equal "$stderr" "$planted:27: rewrite by hand
$planted:28: rewrite by hand"
  assert_equal "$(cat "$planted")" "$(cat "$guarded")"
  run -1 "$REPO_ROOT/tests/guard-paths" --check "$planted"
  assert_equal "$output" "$planted:27: git -C \"\${x%/*}\" status
$planted:28: rm -rf \"\${x:-}\""
  sed -i '27,28d' "$guarded"
  run -0 "$REPO_ROOT/tests/guard-paths" --check "$guarded"
  assert_equal "$output" ""
  run -0 "$REPO_ROOT/tests/guard-paths" "$guarded"
  assert_equal "$output" ""
}

@test "a guarded git or rm -r line with its variable empty stops at once, leaving the repository it runs in as it was" {
  local repo=$BATS_TEST_TMPDIR/repo line before
  git init -q -b dev "$repo"
  echo x >"$repo/x"
  git -C "${repo:?}" add x
  git -C "${repo:?}" commit -q -m "feat: x"
  git -C "${repo:?}" remote add origin https://example.invalid/repo.git
  git -C "${repo:?}" worktree add -q "$repo/wt"
  before=$(git -C "${repo:?}" symbolic-ref HEAD; git -C "${repo:?}" rev-parse HEAD; git -C "${repo:?}" remote -v; ls "$repo")
  for line in 'git -C "${TEAM_HOME:?}" checkout -q --detach' 'git -C "${TEAM_HOME:?}/sub" remote remove origin' \
    'git --git-dir="${mirror:?}" update-ref -d HEAD' 'git --work-tree "${wt:?}" checkout -q -b other' \
    'rm -rf "${wt:?}/x"' 'rm -r "${slots[1]:?}"' 'cd "${wt:?}" && git switch -q --detach'; do
    run ! --separate-stderr env -C "$repo" TEAM_HOME= mirror= wt= bash -c "$line"
    assert_contains "$stderr" "parameter null or not set"
    assert_equal "$(git -C "${repo:?}" symbolic-ref HEAD; git -C "${repo:?}" rev-parse HEAD; git -C "${repo:?}" remote -v; ls "$repo")" "$before"
  done
}

@test "tests/run refuses a TESTS_TEST_SECONDS or TESTS_FILE_MINUTES that is no whole number above 0" {
  local copy=$BATS_TEST_TMPDIR/copy value
  unset TEAM_HOME TESTS_TEST_SECONDS TESTS_FILE_MINUTES
  limits_checkout "$copy"
  for value in '' x 0 -1 1.5 ' 1' 01; do
    TESTS_TEST_SECONDS=$value run -1 --separate-stderr "$copy/tests/run" bats
    assert_equal "$stderr" "run: TESTS_TEST_SECONDS is the seconds a bats test may run, a whole number above 0, not '$value'"
    TESTS_FILE_MINUTES=$value run -1 --separate-stderr "$copy/tests/run" bats
    assert_equal "$stderr" "run: TESTS_FILE_MINUTES is the minutes a bats file may run, a whole number above 0, not '$value'"
  done
}

# tests/shards in a checkout of three bats files, a.bats and b.bats timed and c.bats not.
@test "tests/shards weighs a file by its seconds on this platform, an untimed one by its bytes at the timed rate, and every bytes without timings, from TESTS_TIMINGS' file when set" {
  local copy=$BATS_TEST_TMPDIR/copy column=2
  [[ $(uname -s) != Darwin ]] || column=3
  unset TEAM_HOME
  mkdir -p "$copy/tests"
  copy_bin "$copy/bin"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  head -c 1000 /dev/zero >"$copy/tests/a.bats"
  head -c 500 /dev/zero >"$copy/tests/b.bats"
  head -c 2000 /dev/zero >"$copy/tests/c.bats"
  printf '# timings\nfile\tlinux\tmacos\ntests/a.bats\t10\t20\ntests/b.bats\t5\t10\n' >"$copy/tests/timings.tsv"
  run -0 --separate-stderr "$copy/tests/shards" 2
  # c.bats weighs 2000 bytes at a.bats' and b.bats' 15 seconds (30 on macOS) per 1500 bytes.
  if ((column == 2)); then
    assert_equal "$output" $'1\t20\ttests/c.bats\n2\t10\ttests/a.bats\n2\t5\ttests/b.bats'
  else
    assert_equal "$output" $'1\t40\ttests/c.bats\n2\t20\ttests/a.bats\n2\t10\ttests/b.bats'
  fi
  # TESTS_TIMINGS names the timings in place of tests/timings.tsv, as CI's shards take shard-plan's,
  # and a row for a file the checkout lacks (tests/extra.bats) weighs nothing.
  printf '# fresh\nfile\tlinux\tmacos\ntests/a.bats\t3\t3\ntests/b.bats\t30\t30\ntests/c.bats\t4\t4\ntests/extra.bats\t99\t99\n' >"$BATS_TEST_TMPDIR/fresh.tsv"
  TESTS_TIMINGS=$BATS_TEST_TMPDIR/fresh.tsv run -0 --separate-stderr "$copy/tests/shards" 2
  assert_equal "$output" $'1\t30\ttests/b.bats\n2\t4\ttests/c.bats\n2\t3\ttests/a.bats'
  rm "$copy/tests/timings.tsv"
  run -0 --separate-stderr "$copy/tests/shards" 2
  assert_equal "$output" $'1\t2000\ttests/c.bats\n2\t1000\ttests/a.bats\n2\t500\ttests/b.bats'
}

# Makes <copy> a git checkout on dev whose one commit is its origin/dev too, and prints that
# commit, the head of a run that landed: shards_landed <copy>
shards_landed() {
  local copy=${1:?}
  git init -q -b dev "$copy"
  git -C "${copy:?}" commit -q --allow-empty -m "chore: landed"
  git -C "${copy:?}" update-ref refs/remotes/origin/dev HEAD
  git -C "${copy:?}" rev-parse HEAD
}

# tests/shards update in a git checkout of its own, on a gh stub whose CI run 4242, the merge
# queue's one run, whose head is on the checkout's origin/dev, has two test-shards jobs and two
# jobs of other names, the test job's log holding a bats line too, over timings whose macOS seconds
# it keeps, since CI runs no bats on macOS; then with --to, and on a checkout with more files than
# the run timed.
@test "tests/shards update writes one row per file from the shard jobs' logs, its Linux seconds, and its macOS ones kept from the timings, else empty, to --to's file if given, and keeps the timings from a run that timed under half the files" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  mkdir -p "$copy/tests"
  copy_bin "$copy/bin"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  shards_landed "$copy" >"$STUB_FIXTURES/landed"
  stub_script gh <<'SH'
case "$*" in
  "run list --workflow ci.yml --event merge_group --status success --limit 20 --json databaseId,headSha --jq .[] | [.databaseId, .headSha] | @tsv")
    printf '4242\t%s\n' "$(cat "$STUB_FIXTURES/landed")" ;;
  "run view 4242 --json jobs,headSha,createdAt")
    echo '{"headSha": "abcdef1234567890", "createdAt": "2026-10-31T12:00:00Z", "jobs": [
      {"databaseId": 11, "name": "test-shards (1)"}, {"databaseId": 12, "name": "test-shards (2)"},
      {"databaseId": 30, "name": "test"}, {"databaseId": 40, "name": "shellcheck"}]}' ;;
  "run view 4242 --job 11 --log")
    printf 'test-shards (1)\tRun tests\t2026-10-31T12:01:00.1Z ok tests/a.bats (12s)\n'
    printf 'test-shards (1)\tRun tests\t2026-10-31T12:01:00.2Z ok 3 a test inside it\n'
    printf 'test-shards (1)\tRun tests\t2026-10-31T12:01:00.3Z not ok tests/c.bats (3s)\n' ;;
  "run view 4242 --job 12 --log") printf 'test-shards (2)\tRun tests\t2026-10-31T12:01:00.4Z ok tests/b.bats (7s)\n' ;;
  "run view 4242 --job 30 --log") printf 'test\tRun tests\t2026-10-31T12:01:00.7Z ok tests/z.bats (99s)\n' ;;
  *) echo "unexpected gh $*" >&2; exit 1 ;;
esac
SH
  # a.bats and b.bats keep their macOS seconds; gone.bats, which the run did not time, goes.
  printf '# timings\nfile\tlinux\tmacos\ntests/a.bats\t10\t30\ntests/b.bats\t5\t15\ntests/gone.bats\t1\t1\n' >"$copy/tests/timings.tsv"
  run -0 --separate-stderr "$copy/tests/shards" update
  assert_equal "$output" "tests/shards: wrote tests/timings.tsv from CI run 4242"
  local header="# The seconds each bats file took on Linux, scaled to the median job's speed where its job had 3 or more files to compare, in CI run 4242 (head abcdef1, 2026-10-31T12:00:00Z),"
  header+=$'\n# and on macOS as the timings before it had them, since CI runs no bats on macOS; tests/shards update rewrites it.'
  assert_equal "$(cat "$copy/tests/timings.tsv")" "$header
$(printf 'file\tlinux\tmacos\ntests/a.bats\t12\t30\ntests/b.bats\t7\t15\ntests/c.bats\t3\t')"
  # Only the shard jobs' logs are read.
  assert_equal "$(stub_calls gh | jq -r 'select(.[3] == "--job") | .[4]' | tr '\n' ' ')" "11 12 "

  # A run named on the command line is read without listing the runs; with no timings before it,
  # no file has macOS seconds.
  rm "$copy/tests/timings.tsv"
  : >"$STUB_CALLS/gh.log"
  run -0 --separate-stderr "$copy/tests/shards" update 4242
  assert_equal "$(stub_calls gh | jq -r '.[0:2] | join(" ")' | sort -u)" "run view"
  assert_equal "$(cat "$copy/tests/timings.tsv")" "$header
$(printf 'file\tlinux\tmacos\ntests/a.bats\t12\t\ntests/b.bats\t7\t\ntests/c.bats\t3\t')"

  # With --to, the timings go to that file, the macOS seconds still read from tests/timings.tsv,
  # which stays as it was.
  printf '# timings\nfile\tlinux\tmacos\ntests/a.bats\t10\t30\n' >"$copy/tests/timings.tsv"
  run -0 --separate-stderr "$copy/tests/shards" update --to "$BATS_TEST_TMPDIR/fresh.tsv"
  assert_equal "$output" "tests/shards: wrote $BATS_TEST_TMPDIR/fresh.tsv from CI run 4242"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/fresh.tsv")" "$header
$(printf 'file\tlinux\tmacos\ntests/a.bats\t12\t30\ntests/b.bats\t7\t\ntests/c.bats\t3\t')"
  assert_equal "$(cat "$copy/tests/timings.tsv")" "$(printf '# timings\nfile\tlinux\tmacos\ntests/a.bats\t10\t30')"
  run -0 --separate-stderr "$copy/tests/shards" update 4242 --to "$BATS_TEST_TMPDIR/fresh.tsv"
  assert_equal "$output" "tests/shards: wrote $BATS_TEST_TMPDIR/fresh.tsv from CI run 4242"
  run -2 --separate-stderr "$copy/tests/shards" update --to
  assert_equal "$stderr" "shards: usage: tests/shards <n> | tests/shards plan <jobs> [--files <file>] | tests/shards update [--to <file>] [<run id>]"

  # A run that timed fewer than half the suite's files leaves the timings as they were: the run
  # timed 3 files (a, b and c), of 6 in the checkout's tests/, then of 7.
  for name in a b c d e f; do : >"$copy/tests/$name.bats"; done
  run -0 --separate-stderr "$copy/tests/shards" update --to "$BATS_TEST_TMPDIR/half.tsv"
  : >"$copy/tests/g.bats"
  rm "$BATS_TEST_TMPDIR/fresh.tsv"
  run -1 --separate-stderr "$copy/tests/shards" update --to "$BATS_TEST_TMPDIR/fresh.tsv"
  assert_equal "$stderr" "shards: CI run 4242 printed 3 of 7 files; keeping the timings"
  assert_equal "$output" ""
  [[ ! -e $BATS_TEST_TMPDIR/fresh.tsv ]]
  run -1 --separate-stderr "$copy/tests/shards" update
  assert_equal "$(cat "$copy/tests/timings.tsv")" "$(printf '# timings\nfile\tlinux\tmacos\ntests/a.bats\t10\t30')"
}

# tests/shards update with no run id, in a git checkout of its own, on a gh stub whose runs, newest
# first, are a dispatched run of another branch and the merge queue's, and which lists them as gh
# does: --event's alone, all without it, and --limit's many at most. With no run id, update reads
# the merge queue's runs alone, and of them only one whose head is on the checkout's origin/dev: a
# queue run may pass on a trial commit that never lands, and no such run's seconds are read to plan
# CI's shards.
@test "tests/shards update with no run id reads the merge queue's latest successful run that landed on origin/dev, of its latest 20, never a newer run of another branch or of a trial commit, and reads a given run whatever its event and head" {
  local copy=$BATS_TEST_TMPDIR/copy first landed side runs lost=1111111111111111111111111111111111111111
  unset TEAM_HOME
  mkdir -p "$copy/tests"
  copy_bin "$copy/bin"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  : >"$copy/tests/a.bats"
  # origin/dev holds three commits, first, landed and its tip; side is a commit of the checkout
  # that is off dev, and the checkout's own head; lost is a commit the checkout does not have.
  first=$(shards_landed "$copy")
  git -C "${copy:?}" commit -q --allow-empty -m "chore: landed later"
  landed=$(git -C "${copy:?}" rev-parse HEAD)
  git -C "${copy:?}" commit -q --allow-empty -m "chore: tip"
  git -C "${copy:?}" update-ref refs/remotes/origin/dev HEAD
  git -C "${copy:?}" checkout -q -b side "$landed"
  git -C "${copy:?}" commit -q --allow-empty -m "chore: side"
  side=$(git -C "${copy:?}" rev-parse HEAD)
  stub_script gh <<'SH'
case "$1 $2" in
  "run list")
    event='' filter='' limit=0
    shift 2
    while (($#)); do
      case $1 in --event) event=$2 ;; --jq) filter=$2 ;; --limit) limit=$2 ;; esac
      shift 2
    done
    jq -c --arg event "$event" --argjson limit "$limit" \
      '[.[] | select($event == "" or .event == $event)][:$limit]' "$STUB_FIXTURES/runs.json" |
      jq -r "$filter" ;;
  "run view")
    if [[ " $* " == *" --log "* ]]; then
      printf 'test-shards (1)\tRun tests\t2026-10-31T12:01:00Z ok tests/a.bats (%ss)\n' "${3%??}"
    else
      echo '{"headSha": "abcdef1234567890", "createdAt": "2026-10-31T12:00:00Z", "jobs": [{"databaseId": 11, "name": "test-shards (1)"}]}'
    fi ;;
  *) echo "unexpected gh $*" >&2; exit 1 ;;
esac
SH
  # The queue's newest run passed on a commit the checkout lacks, its second on one that is on
  # dev, behind its tip, and an older one landed too: the second is read.
  jq -n --arg first "$first" --arg landed "$landed" --arg lost "$lost" '[
    {databaseId: 5000, event: "workflow_dispatch", headSha: $landed},
    {databaseId: 4300, event: "merge_group", headSha: $lost},
    {databaseId: 4200, event: "merge_group", headSha: $landed},
    {databaseId: 4100, event: "merge_group", headSha: $first}]' >"$STUB_FIXTURES/runs.json"
  run -0 --separate-stderr "$copy/tests/shards" update --to "$BATS_TEST_TMPDIR/fresh.tsv"
  assert_equal "$output" "tests/shards: wrote $BATS_TEST_TMPDIR/fresh.tsv from CI run 4200"
  assert_equal "$(grep '^tests/' "$BATS_TEST_TMPDIR/fresh.tsv")" $'tests/a.bats\t42\t'
  # It asked for the queue's latest 20 successful runs, each with its head.
  assert_equal "$(stub_calls gh | jq -r 'select(.[1] == "list") | .[:12] | join(" ")')" \
    "run list --workflow ci.yml --event merge_group --status success --limit 20 --json databaseId,headSha"

  # A newest run on a commit the checkout has, the checkout's own head even, that is not on dev
  # is passed over as well.
  jq -n --arg first "$first" --arg side "$side" '[
    {databaseId: 4300, event: "merge_group", headSha: $side},
    {databaseId: 4100, event: "merge_group", headSha: $first}]' >"$STUB_FIXTURES/runs.json"
  run -0 --separate-stderr "$copy/tests/shards" update --to "$BATS_TEST_TMPDIR/side.tsv"
  assert_equal "$output" "tests/shards: wrote $BATS_TEST_TMPDIR/side.tsv from CI run 4100"

  # With no queue run on dev, it says so and writes nothing. The runs, one list a line: none of the
  # queue's runs landed; the one that landed is older than its latest 20; and there is no queue run
  # at all.
  jq -cn --arg landed "$landed" --arg side "$side" --arg lost "$lost" '
    [{databaseId: 5000, event: "workflow_dispatch", headSha: $landed},
      {databaseId: 4300, event: "merge_group", headSha: $lost},
      {databaseId: 4200, event: "merge_group", headSha: $side}],
    [range(20) | {databaseId: (4400 - .), event: "merge_group", headSha: $lost}]
      + [{databaseId: 4200, event: "merge_group", headSha: $landed}],
    [{databaseId: 5000, event: "workflow_dispatch", headSha: $landed}]' >"$BATS_TEST_TMPDIR/lists"
  while IFS= read -r runs; do
    echo "$runs" >"$STUB_FIXTURES/runs.json"
    run -1 --separate-stderr "$copy/tests/shards" update --to "$BATS_TEST_TMPDIR/none.tsv"
    assert_equal "$stderr" "shards: no successful merge queue run of CI that landed on dev to read"
    assert_equal "$output" ""
    [[ ! -e $BATS_TEST_TMPDIR/none.tsv ]]
  done <"$BATS_TEST_TMPDIR/lists"
  # The same in a checkout with no origin/dev, on a run that is read while it has one.
  jq -n --arg landed "$landed" '[{databaseId: 4200, event: "merge_group", headSha: $landed}]' >"$STUB_FIXTURES/runs.json"
  run -0 --separate-stderr "$copy/tests/shards" update --to "$BATS_TEST_TMPDIR/last.tsv"
  assert_equal "$output" "tests/shards: wrote $BATS_TEST_TMPDIR/last.tsv from CI run 4200"
  git -C "${copy:?}" update-ref -d refs/remotes/origin/dev
  run -1 --separate-stderr "$copy/tests/shards" update --to "$BATS_TEST_TMPDIR/none.tsv"
  assert_equal "$stderr" "shards: no successful merge queue run of CI that landed on dev to read"
  [[ ! -e $BATS_TEST_TMPDIR/none.tsv ]]

  # A run id given by hand is read as it is, with no run listed: whatever its event, and whatever
  # its head, here with no origin/dev to be on.
  : >"$STUB_CALLS/gh.log"
  run -0 --separate-stderr "$copy/tests/shards" update 5000 --to "$BATS_TEST_TMPDIR/given.tsv"
  assert_equal "$output" "tests/shards: wrote $BATS_TEST_TMPDIR/given.tsv from CI run 5000"
  run -0 --separate-stderr "$copy/tests/shards" update 4300 --to "$BATS_TEST_TMPDIR/given.tsv"
  assert_equal "$output" "tests/shards: wrote $BATS_TEST_TMPDIR/given.tsv from CI run 4300"
  assert_equal "$(stub_calls gh | jq -r '.[0:2] | join(" ")' | sort -u)" "run view"
}

# tests/shards update on a CI run whose first two shard jobs ran at different speeds: the first
# job's files took what the timings it replaces had them take, the second's twice that. Each job's
# seconds are brought to the run's median speed, so a file is not weighed by the runner it landed
# on: the median job here is half way between the two.
@test "tests/shards update brings each shard job's seconds to the run's median speed, by the files it shares with the timings it replaces" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  mkdir -p "$copy/tests"
  copy_bin "$copy/bin"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  stub_script gh <<'SH'
case "$*" in
  "run view 4242 --json jobs,headSha,createdAt")
    echo '{"headSha": "abcdef1234567890", "createdAt": "2026-10-31T12:00:00Z", "jobs": [
      {"databaseId": 11, "name": "test-shards (1)"}, {"databaseId": 12, "name": "test-shards (2)"},
      {"databaseId": 13, "name": "test-shards (3)"}]}' ;;
  "run view 4242 --job 11 --log")
    printf 'test-shards (1)\tRun tests\t2026-10-31T12:01:00.1Z ok tests/a.bats (100s)\n'
    printf 'test-shards (1)\tRun tests\t2026-10-31T12:01:00.2Z ok tests/b.bats (100s)\n'
    printf 'test-shards (1)\tRun tests\t2026-10-31T12:01:00.3Z ok tests/c.bats (100s)\n' ;;
  "run view 4242 --job 12 --log")
    printf 'test-shards (2)\tRun tests\t2026-10-31T12:01:00.4Z ok tests/d.bats (200s)\n'
    printf 'test-shards (2)\tRun tests\t2026-10-31T12:01:00.5Z ok tests/e.bats (200s)\n'
    printf 'test-shards (2)\tRun tests\t2026-10-31T12:01:00.6Z ok tests/f.bats (200s)\n' ;;
  "run view 4242 --job 13 --log")
    # A job with too few files in the timings to measure its speed is taken as it is: g.bats is
    # new, and h.bats too short to weigh.
    printf 'test-shards (3)\tRun tests\t2026-10-31T12:01:00.7Z ok tests/g.bats (60s)\n'
    printf 'test-shards (3)\tRun tests\t2026-10-31T12:01:00.8Z ok tests/h.bats (2s)\n' ;;
  *) echo "unexpected gh $*" >&2; exit 1 ;;
esac
SH
  printf '# timings\nfile\tlinux\tmacos\n' >"$copy/tests/timings.tsv"
  for name in a b c d e f; do printf 'tests/%s.bats\t100\t\n' "$name" >>"$copy/tests/timings.tsv"; done
  printf 'tests/h.bats\t2\t\n' >>"$copy/tests/timings.tsv"
  run -0 --separate-stderr "$copy/tests/shards" update 4242
  assert_equal "$(grep -v '^#' "$copy/tests/timings.tsv")" "$(printf 'file\tlinux\tmacos\ntests/a.bats\t150\t\ntests/b.bats\t150\t\ntests/c.bats\t150\t\ntests/d.bats\t150\t\ntests/e.bats\t150\t\ntests/f.bats\t150\t\ntests/g.bats\t60\t\ntests/h.bats\t2\t')"
}

# tests/shards update ending by die after it made its scratch, on a gh stub whose CI run 4343
# has no shard job and whose run 4444's shard job log cannot be read.
@test "tests/shards update that ends by die after making its scratch leaves nothing in its TMPDIR" {
  local copy=$BATS_TEST_TMPDIR/copy
  unset TEAM_HOME
  mkdir -p "$copy/tests"
  copy_bin "$copy/bin"
  link_shared tests-shards "$REPO_ROOT/tests/shards" "$copy/tests/shards"
  stub_script gh <<'SH'
case "$*" in
  "run view 4343 --json jobs,headSha,createdAt")
    echo '{"headSha": "abcdef1234567890", "createdAt": "2026-10-31T12:00:00Z", "jobs": [{"databaseId": 30, "name": "test"}]}' ;;
  "run view 4444 --json jobs,headSha,createdAt")
    echo '{"headSha": "abcdef1234567890", "createdAt": "2026-10-31T12:00:00Z", "jobs": [{"databaseId": 11, "name": "test-shards (1)"}]}' ;;
  *) echo "unexpected gh $*" >&2; exit 1 ;;
esac
SH
  printf '# timings\nfile\tlinux\tmacos\ntests/a.bats\t10\t30\n' >"$copy/tests/timings.tsv"
  cp "$copy/tests/timings.tsv" "$BATS_TEST_TMPDIR/timings.before"
  run -1 --separate-stderr "$copy/tests/shards" update 4343
  assert_equal "$stderr" "shards: CI run 4343 printed no per-file seconds in a shard job"
  assert_equal "$(ls -A "$TMPDIR")" ""
  run -1 --separate-stderr "$copy/tests/shards" update 4444
  assert_contains "$stderr" "shards: cannot read the log of test-shards (1) in CI run 4444"
  assert_equal "$(ls -A "$TMPDIR")" ""
  # The timings are left as they were.
  cmp "$copy/tests/timings.tsv" "$BATS_TEST_TMPDIR/timings.before"
}

# The timings are data tests/shards reads: each row names a bats file that exists, with whole
# seconds on Linux and on macOS whole seconds or none (a file CI timed only since it ran no bats
# on macOS, which tests/shards weighs there by its bytes), so a removed file takes its row with it.
@test "tests/timings.tsv names only bats files that exist, each with its Linux seconds and its macOS ones or none" {
  local file linux macos rows=0
  while IFS=$'\t' read -r file linux macos; do
    [[ $file == \#* || $file == file ]] && continue
    rows=$((rows + 1))
    [[ -f $REPO_ROOT/$file && $file =~ ^tests/[^/]+\.bats$ ]] || { echo "timings name $file, no bats file" >&2; return 1; }
    [[ $linux =~ ^[0-9]+$ ]] || { echo "$file has no whole seconds on Linux" >&2; return 1; }
    [[ $macos =~ ^[0-9]*$ ]] || { echo "$file has macOS seconds that are not whole" >&2; return 1; }
  done <"$REPO_ROOT/tests/timings.tsv"
  ((rows > 0))
}

# The README's inventory is pasted from the ops load check; the eval mocks' _tools.json, which the
# toolkit tests hold to the server's own tools/list, says what it must still be.
@test "each production toolkit's README inventory is exactly its server's tools" {
  local kit listed want
  for kit in prod-read prod-write prod-mongo vercel-read; do
    listed=$(sed -n '/^```text$/,/^```$/p' "$REPO_ROOT/toolkits/$kit/README.md" | grep '^mcp__' | sort)
    want=$(jq -r --arg kit "$kit" '.tools[] | "mcp__\($kit)__\(.name)"' "$REPO_ROOT/toolkits/$kit/evals/mocks/$kit/_tools.json" | sort)
    [[ -n $want ]]
    assert_equal "$listed" "$want"
  done
}

# The problems with the gotchas SOP <file>, one per line, given the registry's project names:
# gotchas_problems <file> <name>...
gotchas_problems() {
  awk -v names="${*:2}" '
    function close_entry() {
      if (heading != "" && (why != 1 || seen != 1))
        printf "%s: %d Why: and %d Seen: lines, not one each\n", heading, why, seen
    }
    BEGIN { n = split(tolower(names), name, " ") }
    /^## / { close_entry(); heading = $0; why = seen = 0; entries++ }
    /^Why: / { why++ }
    /^Seen: / { seen++; next }
    /(^|[^[:alnum:]_])T[0-9]+([^[:alnum:]_]|$)/ { printf "line %d names a task outside a Seen: line\n", NR }
    {
      for (i = 1; i <= n; i++)
        if (index(tolower($0), name[i])) printf "line %d names the project %s outside a Seen: line\n", NR, name[i]
    }
    END {
      close_entry()
      if (entries < 1 || entries > 12) printf "%d entries, not 1 to 12\n", entries
    }' "$1"
}

# The gotchas SOP stays a short list of general rules, the stories on their Seen: lines only.
@test "the platform gotchas SOP: at most 12 general rules, each with one Why: and one Seen: line" {
  local sop=$REPO_ROOT/sops/platform-gotchas.md
  [[ -f $sop ]] || { echo "sops/platform-gotchas.md is missing" >&2; return 1; }
  cp "$BATS_TEST_DIRNAME/fixtures/projects.toml" "$TEAM_HOME/"
  run_bin -0 team project --list
  ((${#lines[@]} >= 1))
  run -0 gotchas_problems "$sop" "${lines[@]}"
  assert_equal "$output" ""
}

# The templates in templates/briefs/ (not the partials, those in its directories) but ops whose
# ## Rules section lacks the gotchas line, read from the code checkout, one per line:
# briefs_without_gotchas <dir>
briefs_without_gotchas() {
  local file
  for file in "$1"/*.md; do
    [[ $(basename "$file") != ops.md ]] || continue
    awk '/^## / { rules = ($0 == "## Rules") }
      rules && $0 == "Read `{{team_code}}/sops/platform-gotchas.md` before your first command." { found = 1 }
      END { exit !found }' "$file" || basename "$file"
  done
}

# Every worker reads the gotchas SOP first, whatever its brief, a template added later included.
# The SOP is code, so the brief names it in the code checkout, which the team home never holds.
@test "every brief template tells its worker to read the gotchas SOP before its first command" {
  [[ -f $REPO_ROOT/sops/platform-gotchas.md ]] || { echo "sops/platform-gotchas.md is missing" >&2; return 1; }
  run -0 find "$REPO_ROOT/templates/briefs" -maxdepth 1 -name '*.md'
  ((${#lines[@]} >= 11))
  run -0 briefs_without_gotchas "$REPO_ROOT/templates/briefs"
  assert_equal "$output" ""
  # So does a template's variant before the PR, which team-brief renders in its place.
  run -0 find "$REPO_ROOT/templates/briefs/before-pr" -maxdepth 1 -name '*.md'
  ((${#lines[@]} >= 2))
  run -0 briefs_without_gotchas "$REPO_ROOT/templates/briefs/before-pr"
  assert_equal "$output" ""
}

# The ops session reads nothing outside its worktree, the coordinator passing it the brief's text,
# and runs no shell, so the gotchas do not apply to it: its brief names no path outside it.
@test "the ops brief template names no path outside the ops session's worktree" {
  run grep -nE '\{\{(team_home|team_code|team_bin|plan)\}\}|platform-gotchas' "$REPO_ROOT/templates/briefs/ops.md"
  assert_equal "$status" 1
  assert_equal "$output" ""
}

@test "bin/lib/guarded's areas are the ledger's guarded areas in their order, each @ naming own or a registered project" {
  local lines fields names
  lines=$(grep -v -e '^#' -e '^$' "$REPO_ROOT/bin/lib/guarded")
  fields=$(cut -d ' ' -f 1 <<<"$lines")
  assert_equal "$(cut -d @ -f 1 <<<"$fields" | uniq | jq -Rsc 'split("\n")[:-1]')" \
    '["ci","migrations","deploy","permissions","secrets","guardrails"]'
  assert_equal "$(cut -d @ -f 1 <<<"$fields" | uniq | jq -Rsc 'split("\n")[:-1]')" \
    "$(jq -L "$REPO_ROOT/bin/lib" -nc 'include "ledger"; include "upcast"; guarded_areas')"
  # Every line is its area, an optional @<project>, one space and a pattern.
  assert_equal "$(grep -Evc '^[a-z]+(@[a-z0-9-]+)? [^ ]' <<<"$lines" || true)" 0
  names=$(sed -n 's/^\[\([a-z0-9-]*\)\]$/\1/p' "$REPO_ROOT/tests/fixtures/projects.toml")
  [[ -n $names ]]
  while IFS= read -r field; do
    [[ $field == *@* ]] || continue
    [[ ${field#*@} == own ]] || grep -Fxq -- "${field#*@}" <<<"$names" ||
      { echo "bin/lib/guarded's $field names no project of the registry fixture" >&2; return 1; }
  done <<<"$fields"
  # The team's own lines are its guardrails, and Conventioner's its permissions.
  assert_equal "$(grep -o '@[a-z0-9-]*' <<<"$fields" | sort -u | jq -Rsc 'split("\n")[:-1]')" '["@conventioner","@own"]'
  assert_equal "$(grep '@own$' <<<"$fields" | sort -u)" guardrails@own
  assert_equal "$(grep '@conventioner$' <<<"$fields" | sort -u)" permissions@conventioner
}

# The reviewer App's constant (review_app in bin/lib/team.sh) is committed code, never a record:
# one id=<n> line and one slug=<s> line, which review_app reads as the App's, and the short list
# holds its path and team-review-check's as the team's own guardrails.
@test "bin/lib/review-app is one id and one slug, and it and team-review-check are guardrails" {
  local file=$REPO_ROOT/bin/lib/review-app path patterns form=$'^id=[1-9][0-9]*\nslug=[a-z0-9]([a-z0-9-]*[a-z0-9])?$'
  [[ -f $file ]] || { echo "bin/lib/review-app is missing, so the reviewer App is off" >&2; return 1; }
  [[ $(cat "$file") =~ $form ]] ||
    { echo "bin/lib/review-app is not one id=<n> line and one slug=<s> line" >&2; return 1; }
  run bash -c 'source "$1/bin/lib/team.sh" && review_app' _ "$REPO_ROOT"
  assert_equal "$status" 0
  assert_equal "$output" "$(sed -n 's/^id=//p' "$file") $(sed -n 's/^slug=//p' "$file")"
  patterns=$(sed -n 's/^guardrails@own //p' "$REPO_ROOT/bin/lib/guarded")
  for path in bin/lib/review-app bin/team-review-check; do
    grep -Eiqx -f <(printf '%s\n' "$patterns") <<<"$path" || { echo "bin/lib/guarded holds no guardrails@own line for $path" >&2; return 1; }
  done
}

# The list of repositories beside the team's own whose agent-review the reviewer App posts
# (review_app_repos in bin/lib/team.sh) is committed code too: review_app_repos reads it with no
# error, and each repository it names is one the registry fixture registers, in any case, so a
# typo in the committed list fails here before the doctor's warning would name it.
@test "the committed bin/lib/review-app-repos reads with no error and names only repositories the registry fixture registers" {
  local repos repo
  [[ -f $REPO_ROOT/bin/lib/review-app-repos ]] || { echo "bin/lib/review-app-repos is missing, so the App posts for no project but the team's own" >&2; return 1; }
  run bash -c 'source "$1/bin/lib/team.sh" && review_app_repos' _ "$REPO_ROOT"
  assert_equal "$status" 0
  [[ -n $output ]] || { echo "bin/lib/review-app-repos names no repository" >&2; return 1; }
  repos=$(sed -n 's/^repo = "\(.*\)"$/\1/p' "$REPO_ROOT/tests/fixtures/projects.toml")
  while IFS= read -r repo; do
    grep -Fixq -- "$repo" <<<"$repos" || { echo "bin/lib/review-app-repos names $repo, which tests/fixtures/projects.toml registers no project at" >&2; return 1; }
  done <<<"$output"
}

# The assistant's read session reads production, so its launcher, its settings and its role
# prompt are named to Daniel in the post on the merge, as the assistant's own are.
@test "the assistant's read session's launcher, settings and role prompt are guardrails" {
  local path patterns
  patterns=$(sed -n 's/^guardrails@own //p' "$REPO_ROOT/bin/lib/guarded")
  for path in bin/claude-assistant-read assistant-read.settings.json roles/assistant-read.md; do
    [[ -e $REPO_ROOT/$path ]] || { echo "$path is missing" >&2; return 1; }
    grep -Eiqx -f <(printf '%s\n' "$patterns") <<<"$path" || { echo "bin/lib/guarded holds no guardrails@own line for $path" >&2; return 1; }
  done
}

# What holds a lead to writing no code is its toolkit's settings and definition, so a change to
# either merges only on a guard review's pass too.
@test "each file of the lead toolkit is a guardrail" {
  local path patterns
  patterns=$(sed -n 's/^guardrails@own //p' "$REPO_ROOT/bin/lib/guarded")
  for path in settings.json agents/helper.md roles/builder.md .claude-plugin/plugin.json; do
    [[ -e $REPO_ROOT/toolkits/lead/$path ]] || { echo "toolkits/lead/$path is missing" >&2; return 1; }
    grep -Eiqx -f <(printf '%s\n' "$patterns") <<<"toolkits/lead/$path" ||
      { echo "bin/lib/guarded holds no guardrails@own line for toolkits/lead/$path" >&2; return 1; }
  done
}

# A builder, planner or reviewer refused with no allowed way named takes only a way of
# sops/denials.md: each of their denial sections points at it, and the short list holds it, so a
# change to what they may take is named to Daniel in the post on the merge (T955).
@test "the builder's, planner's and reviewer's denial sections name sops/denials.md, which has its four sections and is a guardrail" {
  local role section patterns
  for role in builder planner reviewer; do
    section=$(awk '$0 == "## When something is denied" { on = 1; next } /^## / { on = 0 } on' "$REPO_ROOT/roles/$role.md")
    [[ $section == *'`~/agent-team/sops/denials.md`'* ]] ||
      { echo "roles/$role.md's denial section does not name sops/denials.md" >&2; return 1; }
  done
  assert_equal "$(grep -E '^##? ' "$REPO_ROOT/sops/denials.md")" "$(
    printf '%s\n' "# SOP: a denial's standing ways" '## When a standing way applies' '## The ways' \
      '## What it never covers' '## What you report'
  )"
  patterns=$(sed -n 's/^guardrails@own //p' "$REPO_ROOT/bin/lib/guarded")
  grep -Eiqx -f <(printf '%s\n' "$patterns") <<<sops/denials.md ||
    { echo "bin/lib/guarded holds no guardrails@own line for sops/denials.md" >&2; return 1; }
}

# A refusal that gives no reason has a standing way of its own, the same command once more, so a
# worker whose browser test, or team script its brief or role names, is refused so runs it once
# more before it asks (T1133). Each limit on it is a phrase of the SOP, so taking one out fails
# here.
@test "sops/denials.md's fifth way runs a command refused with no reason once more, within each of its limits" {
  local file=$REPO_ROOT/sops/denials.md limit
  while IFS= read -r limit; do
    grep -qF -- "$limit" "$file" || { echo "sops/denials.md no longer says: $limit" >&2; return 1; }
  done <<'LIMITS'
Each is taken once, in this order.
5. After a refusal that gives no reason ("Permission to use Bash with command ... has been denied" and nothing more)
the same command once more, as a call of its own, without the parts it does not need
without any part a deny rule of yours names, and not at all when what is left still matches one.
a call of their acts that had a part a deny rule names
a browser, a server or a sandbox for the project's own tests
runs `team` scripts your brief or role names
itself or through a script it runs
Such a `team` script is covered although its own work reaches the network or changes the task branch's refs; it is never covered when the call, or a script it runs, touches a secret or production, or merges, approves or answers anything.
and run what you leave out no other way.
All of these hold; for way 5 they are asked of the command as it runs again:
A kernel refusal is never covered
Every file it wrote is in your write set
Every part of the call was one of the acts the ways below cover
It read or wrote no guarded path:
nothing under `~/.claude/` or `~/.config/`;
no path a Read, Edit or Bash deny rule of yours names
nothing under `~/.no-mistakes/`
A call with any such part, left out or not, stays a `blocked` report
but for what way 5 says of a `team` script's own work
It reads or writes a secret: a key, token or credential file, or an `.env` file but a committed template such as `.env.example`.
It starts a container, a session or another agent, or a server, a browser or a sandbox that way 5 does not allow.
It reaches the network:
It changes git's config, refs or history
It kills or deletes anything.
It touches production, or merges, approves or answers anything
It runs `sudo`, `docker`, `systemctl`, `op` or `claude`, or a `team` script that way 5 does not allow.
It writes outside your write set.
never a redo of a redo
A redo refused again is a `blocked` report with both refusals, and no further way.
LIMITS
}

# The names team-janitor tmp may remove (bin/lib/tmp-leftovers): each line a maker, a project of
# the registry fixture or bats, and an expression that begins with at least 6 literal characters
# and holds no |, so no alternation widens it past that beginning, and none is a name another
# program makes: mktemp's default, systemd's, Claude Code's, pytest's, Node's, a browser's or
# Go's. The three lines sops/tmp.md argues for, a tool's own name each, are excepted as written.
# Says the first line it refuses on stderr and fails: leftovers_hold <file>
leftovers_hold() {
  local file=$1 names line maker expression name count=0
  names=$(sed -n 's/^\[\([a-z0-9-]*\)\]$/\1/p' "$REPO_ROOT/tests/fixtures/projects.toml")
  while IFS= read -r line; do
    [[ -n $line && $line != '#'* ]] || continue
    count=$((count + 1))
    case $line in
      'go go-build[0-9]+') continue ;;
      'node-gyp node-gyp-tmp-[A-Za-z0-9]{6}') continue ;;
      'puppeteer puppeteer_dev_chrome_profile-[A-Za-z0-9]{6}') continue ;;
    esac
    [[ $line =~ ^([a-z0-9-]+)\ ([^[:space:]]+)$ ]] || { echo "bin/lib/tmp-leftovers: '$line' is not <maker> <expression>" >&2; return 1; }
    maker=${BASH_REMATCH[1]} expression=${BASH_REMATCH[2]}
    [[ $maker == bats ]] || grep -Fxq -- "$maker" <<<"$names" ||
      { echo "bin/lib/tmp-leftovers: the maker of '$line' is neither bats nor a project of the registry fixture" >&2; return 1; }
    [[ $expression =~ ^[A-Za-z0-9_-]{6} ]] ||
      { echo "bin/lib/tmp-leftovers: '$expression' does not begin with 6 literal characters" >&2; return 1; }
    [[ $expression != *'|'* ]] ||
      { echo "bin/lib/tmp-leftovers: '$expression' holds a |, which would widen the names it removes" >&2; return 1; }
    for name in tmp.AbCdEfGhIj systemd-private-x claude-1000 pytest-of-user node-compile-cache \
      node-gyp-tmp-AbC123 playwright-transform-cache-1000 playwright_chromiumdev_profile-AbC123 \
      puppeteer_dev_chrome_profile-AbC123 go-build123456789; do
      if [[ $name =~ ^($expression)$ ]]; then
        echo "bin/lib/tmp-leftovers: '$expression' matches $name, which is not the team's" >&2
        return 1
      fi
    done
  done <"$file"
  ((count >= 12))
}

@test "every line of bin/lib/tmp-leftovers is a maker and an expression that begins with 6 literal characters, holds no | and matches no other program's name" {
  leftovers_hold "$REPO_ROOT/bin/lib/tmp-leftovers"
}

@test "the leftovers' check refuses a line for a tool's own name other than the three excepted" {
  local line
  for line in 'agent-team node-compile-cache' 'agent-team go-build[0-9]+' 'conventioner puppeteer_dev_chrome_profile-.*'; do
    { cat "$REPO_ROOT/bin/lib/tmp-leftovers"; echo "$line"; } >"$BATS_TEST_TMPDIR/tmp-leftovers"
    run leftovers_hold "$BATS_TEST_TMPDIR/tmp-leftovers"
    assert_equal "$status" 1
    [[ $output == *"matches "*", which is not the team's" ]]
  done
}

@test "the leftovers' check refuses a line whose expression widens itself with an alternation" {
  { cat "$REPO_ROOT/bin/lib/tmp-leftovers"; echo 'no-mistakes nm-cli-home-[0-9]+|[a-z]+'; } >"$BATS_TEST_TMPDIR/tmp-leftovers"
  run leftovers_hold "$BATS_TEST_TMPDIR/tmp-leftovers"
  assert_equal "$status" 1
  assert_equal "$output" "bin/lib/tmp-leftovers: 'nm-cli-home-[0-9]+|[a-z]+' holds a |, which would widen the names it removes"
}
