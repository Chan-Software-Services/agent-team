#!/usr/bin/env bats
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the disk line, what the Go build cache and Rust build output hold against their caps
# and how many job tmps team-janitor disk cleared today, as team-janitor disk status --json says
# it, on a fixture Go cache at the sandbox's ~/.cache/go-build (TEAM_GO_CACHE, as doctor_machine
# sets it), a fixture Rust project whose worktrees hold profile directories of real bytes, and the
# sandbox's disk.json, never the machine's own.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  tools_at arch
  only_checks 251-disk.sh
  GC=$TEAM_GO_CACHE
  RECORD=$HOME/.local/state/agent-team/janitor/disk.json
}

FIX="fix: team-janitor disk trims it; team-janitor disk status names it"

# A Go build cache at $GC, its README Go's, with one entry of <kb> kilobytes: go_cache <kb>
go_cache() {
  mkdir -p "$GC/0a"
  echo 'This directory holds cached build artifacts from the Go build system.' >"$GC/README"
  head -c $(($1 * 1024)) /dev/zero >"$GC/0a/0a1b-a"
}

# The cache's size as the line says it, from du as the status measures it.
gc_size() {
  local kb
  kb=$(du -sk "$GC" | cut -f 1)
  echo "$(((kb + 512) / 1024)) MB"
}

# A registry of one Rust project, rusty (the rust toolkit, a git pool of worktrees 1 and 2) under
# the sandbox's HOME, with a profile directory of <kb> kilobytes in each worktree <n> given:
# rust_dirs <kb> <worktree>...
rust_dirs() {
  local kb=$1 n dir
  cat >"$TEAM_HOME/projects.toml" <<TOML
[rusty]
repo = "o/rusty"
path = "projects/rusty"
base = "main"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = ["rust"]

[rusty.pool]
provider = "git"
slots = ["projects/rusty/.claude/worktrees/1", "projects/rusty/.claude/worktrees/2"]
TOML
  shift
  for n in "$@"; do
    dir=$HOME/projects/rusty/.claude/worktrees/$n/target/debug
    mkdir -p "$dir/deps"
    : >"$dir/.cargo-lock"
    head -c $((kb * 1024)) /dev/zero >"$dir/deps/libx.rlib"
  done
}

# The Rust build output as the line says it, from du as the status measures it.
rust_size() {
  local kb=0 dir
  for dir in "$HOME"/projects/rusty/.claude/worktrees/*/target/debug; do
    kb=$((kb + $(du -sk "$dir" | cut -f 1)))
  done
  echo "$(((kb + 512) / 1024)) MB"
}

# The record of a run today, as team-janitor disk writes it, with <count> job tmps of <kb>
# kilobytes cleared today: cleared_today <count> <kb>
cleared_today() {
  mkdir -p "${RECORD%/*}"
  jq -n --arg at "$(date -u +%FT%TZ)" --argjson count "$1" --argjson kb "$2" \
    '{schema: "team-disk/1", at: $at, ok: true,
      go: {path: null, kb: null, cap_kb: 10485760, trimmed_today: {entries: 0, kb: 0}, over_cap_said: null},
      jobs: {cleared_today: {count: $count, kb: $kb}}}' >"$RECORD"
}

# Put <body> (the lines of a script) in place of team-janitor: janitor_is <line>...
janitor_is() {
  printf '%s\n' '#!/usr/bin/env bash' "$@" >"$CODE_CHECKOUT/bin/team-janitor.new"
  chmod +x "$CODE_CHECKOUT/bin/team-janitor.new"
  mv "$CODE_CHECKOUT/bin/team-janitor.new" "$CODE_CHECKOUT/bin/team-janitor"
}

@test "the disk line passes with the status' line, the cache's path under ~" {
  run_bin -0 team-doctor
  assert_equal "$output" "PASS disk: no Go build cache at ~/.cache/go-build; no Rust build output; 0 job tmps cleared today (0 MB)"
  TEAM_GO_CACHE='' run_bin -0 team-doctor
  assert_equal "$output" "PASS disk: no Go build cache (GOCACHE is off); no Rust build output; 0 job tmps cleared today (0 MB)"
  go_cache 3072
  cleared_today 4 2202010
  run_bin -0 team-doctor
  assert_equal "$output" "PASS disk: Go build cache $(gc_size) of its 10.0 GiB cap at ~/.cache/go-build; no Rust build output; 4 job tmps cleared today (2.1 GiB)"
  # It is the status' own line, the home directory as ~.
  run_bin -0 team-janitor disk status
  assert_equal "$output" "Go build cache $(gc_size) of its 10.0 GiB cap at $GC; no Rust build output; 4 job tmps cleared today (2.1 GiB)"
  # A cache at its cap is not over it.
  TEAM_GO_CACHE_CAP_KB=$(du -sk "$GC" | cut -f 1) run_bin -0 team-doctor
  assert_equal "$(line_of disk)" "PASS disk: Go build cache $(gc_size) of its $(gc_size) cap at ~/.cache/go-build; no Rust build output; 4 job tmps cleared today (2.1 GiB)"
}

@test "over its cap the disk line warns with the status' line and its fix" {
  go_cache 3072
  cleared_today 1 2048
  export TEAM_GO_CACHE_CAP_KB=2048
  local reason
  reason="Go build cache $(gc_size) of its 2 MB cap at ~/.cache/go-build, over its cap; no Rust build output; 1 job tmp cleared today (2 MB)"
  run_bin -0 team-doctor
  assert_equal "$output" "WARN disk: $reason; $FIX"
  # --json gives the verdict, the reason and the fix apart.
  run_bin -0 --separate-stderr team-doctor --json
  jq -e --arg reason "$reason" --arg fix "${FIX#fix: }" '.[] | select(.check == "disk")
    | .verdict == "WARN" and .reason == $reason and .fix == $fix' <<<"$output"
}

@test "the disk line says Rust build output against its cap, and warns past it, each part with its own words" {
  go_cache 3072
  cleared_today 1 2048
  rust_dirs 1536 1 2
  # A disk with 1 GiB free, so the Rust cap is the 40 GiB every disk gets, whatever this one holds.
  export TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/stubs
  stub_command df
  stub_reply df $'Filesystem 1024-blocks Used Available Capacity Mounted on\n/x 9 0 1048576 0% /'
  local rust
  rust=$(rust_size)
  # Under the cap: a PASS with the Rust part between the Go part and the jobs part.
  run_bin -0 team-doctor
  assert_equal "$output" "PASS disk: Go build cache $(gc_size) of its 10.0 GiB cap at ~/.cache/go-build; Rust build output $rust of its 40.0 GiB cap in 2 worktrees; 1 job tmp cleared today (2 MB)"
  rm -rf "${HOME:?}/projects/rusty/.claude/worktrees/2"
  run_bin -0 team-doctor
  assert_equal "$output" "PASS disk: Go build cache $(gc_size) of its 10.0 GiB cap at ~/.cache/go-build; Rust build output $(rust_size) of its 40.0 GiB cap in 1 worktree; 1 job tmp cleared today (2 MB)"
  # Over the Rust cap alone: a WARN naming that part, with the fix.
  rust_dirs 1536 1 2
  rust=$(rust_size)
  TEAM_RUST_TARGET_CAP_KB=2048 run_bin -0 team-doctor
  assert_equal "$output" "WARN disk: Go build cache $(gc_size) of its 10.0 GiB cap at ~/.cache/go-build; Rust build output $rust of its 2 MB cap in 2 worktrees, over its cap; 1 job tmp cleared today (2 MB); $FIX"
  # Over both caps: each part says it.
  TEAM_GO_CACHE_CAP_KB=2048 TEAM_RUST_TARGET_CAP_KB=2048 run_bin -0 team-doctor
  assert_equal "$output" "WARN disk: Go build cache $(gc_size) of its 2 MB cap at ~/.cache/go-build, over its cap; Rust build output $rust of its 2 MB cap in 2 worktrees, over its cap; 1 job tmp cleared today (2 MB); $FIX"
  # A Rust part at its cap is not over it.
  TEAM_RUST_TARGET_CAP_KB=$(($(du -sk "$HOME/projects/rusty/.claude/worktrees/1/target/debug" | cut -f 1) * 2)) run_bin -0 team-doctor
  [[ $(line_of disk) == "PASS disk: "* ]]
}

@test "when the status does not answer the disk line warns naming its first error" {
  local fix="fix: fix what it names, then run team-doctor again"
  TEAM_GO_CACHE_CAP_KB=lots run_bin -0 team-doctor
  assert_equal "$output" \
    "WARN disk: \`team-janitor disk status\` did not answer: TEAM_GO_CACHE_CAP_KB is 'lots', not a whole number of kilobytes; $fix"
  # A status that prints no reading is one that did not answer.
  janitor_is 'echo "{}"'
  run_bin -0 team-doctor
  assert_equal "$output" "WARN disk: \`team-janitor disk status\` did not answer: it printed no team-disk-status/1 reading; $fix"
  janitor_is "echo '{\"schema\": \"team-disk-status/1\", \"go\": {\"path\": \"/x\", \"cap_kb\": 1}}'"
  run_bin -0 team-doctor
  assert_equal "$output" "WARN disk: \`team-janitor disk status\` did not answer: it printed no team-disk-status/1 reading; $fix"
  # Nor does one that leaves its Rust part out.
  janitor_is "echo '{\"schema\": \"team-disk-status/1\", \"go\": {\"path\": null, \"cap_kb\": 1, \"over_cap\": false, \"none\": \"no Go build cache\"}, \"jobs\": {\"cleared_today\": {\"count\": 0, \"kb\": 0}}}'"
  run_bin -0 team-doctor
  assert_equal "$output" "WARN disk: \`team-janitor disk status\` did not answer: it printed no team-disk-status/1 reading; $fix"
  # Nor does one that fails saying nothing.
  janitor_is 'exit 1'
  run_bin -0 team-doctor
  assert_equal "$output" "WARN disk: \`team-janitor disk status\` did not answer: it exited 1, naming no error; $fix"
}

@test "team-doctor --help documents the disk line" {
  run_bin -0 team-doctor --help
  grep -qE '^  disk +`team-janitor disk status --json`: what the Go build cache and Rust build output$' <<<"$output"
}
