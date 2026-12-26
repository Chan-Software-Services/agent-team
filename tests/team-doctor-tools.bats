#!/usr/bin/env bats
# shellcheck disable=SC2153 # LOCK and the other globals are helpers/doctor.bash's
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the tool lines, tools.lock and the OS; team-doctor*.bats hold the other lines.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
}

# Every tool line of <os> fails, naming that OS's install command, when every tool is <version>
# ("-" for missing, else one below every minimum, so Claude Code's fails too). The whole doctor,
# since "nothing else fails" reads every line.
every_tool_fails() {
  local os=$1 version=$2 name source line
  tools_at "$os" "$version"
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  while IFS=$'\t' read -r name _ _ source; do
    line=$(line_of "tool $name")
    if [[ $version == - ]]; then
      assert_equal "$line" "FAIL tool $name: not installed; fix: $source"
    else
      [[ $line == "FAIL tool $name: "*"; fix: $source" ]] ||
        { echo "tool $name: $line" >&2; return 1; }
    fi
  done < <(lock_tools "$os")
  # Nothing else fails: the doctor's own git, jq and date still work. Without op, the 1password line
  # warns too, without docker the docker line points at its tool line, and without opencode the
  # gate-agent line does, without no-mistakes the gate daemon line warns, and without uv the gate uv
  # line does. On macOS the confine line warns, as on any Mac.
  if [[ $version == - ]]; then
    assert_contains "$(line_of 1password)" "WARN 1password: op is not installed,"
    assert_equal "$(line_of docker)" "FAIL docker: docker is not installed; fix: the tool docker line's fix"
    assert_equal "$(line_of gate-agent)" "FAIL gate-agent: opencode is not installed, so the wrapper has nothing to run; fix: the tool opencode line's fix"
  else
    # An opencode that is not version 2 is no gate: the wrapper refuses to start it, so the probe
    # fails.
    assert_contains "$(line_of gate-agent)" "FAIL gate-agent: config.yaml runs the gate on opencode through ~/.no-mistakes/bin/opencode-gate, but a probe of its command-guard plugin on a fake model failed: opencode never asked the probe's model for a reply (opencode exited 1, its last line: opencode-gate: opencode --version says opencode v$version, not OpenCode 2,"
  fi
  assert_equal "$(unpassed | grep -v '^.... tool ' | grep -v '^WARN 1password: op ' |
    grep -v '^FAIL docker: docker is not installed;' | grep -v '^FAIL gate-agent: opencode is not installed,' |
    grep -v '^FAIL gate-agent: config.yaml runs the gate on opencode through .*, not OpenCode 2,' |
    grep -v '^WARN gate daemon: unknown, since no-mistakes is not installed;' |
    grep -v '^WARN gate uv: unknown, since uv is not installed;' |
    { [[ $os == macos ]] && grep -v '^WARN confine: this machine has no Landlock (ABI 0),' || cat; } || true)" ""
}

# <lock> (default bin/lib/tools.lock) has the shape bin/lib/tools.jq reads: each tool a name, a
# version_cmd, a pattern, and a pin or a min with its sources, or a GitHub release or fork, or a
# download.
lock_has_its_shape() {
  jq -e '.tools | length > 0 and all(.[];
      (.name | type == "string") and (.version_cmd | type == "string") and (.version_pattern | type == "string")
      and (.pin_mismatch // "FAIL" | IN("WARN", "FAIL"))
      and if has("from") then
        ([has("pin"), has("min"), has("source")] | any | not)
        and (.dir | type == "object" and length > 0 and (keys - ["arch", "macos"] == []))
        and (.from | IN("release", "fork", "download")) and has(.from)
        and ((has("release") | not) or ((.release.repo | test("^[^/]+/[^/]+$")) and ("\(.name)-" as $prefix | .release.tag | ltrimstr($prefix) | test("^v[0-9]+(\\.[0-9]+)+$"))
          and (.release.sha256 | keys == ["darwin-amd64", "darwin-arm64", "linux-amd64"])
          and (.release.sha256 | all(.[]; test("^[0-9a-f]{64}$")))))
        # A fork is built at a commit past upstream'\''s release, so its version is git describe of
        # that commit: <tag without v>-<commits since>-g<the commit'\''s first 7>.
        and ((has("fork") | not) or (has("release") and (.fork.repo | test("^[^/]+/[^/]+$"))
          and (.fork.commit | test("^[0-9a-f]{40}$"))
          and ("^\(.release.tag | ltrimstr("v") | gsub("\\."; "\\."))-[0-9]+-g\(.fork.commit[:7])$" as $describe
            | .fork.version | test($describe))))
        # A download names its version in every archive'\''s URL, so a half-bumped pin fails, and
        # member is where the archive holds the tool'\''s binary.
        and ((has("download") | not) or ((.download.version | test("^[0-9]+(\\.[0-9]+)+$"))
          and (.download.index | test("^https://"))
          and (.download.archives | keys == ["darwin-amd64", "darwin-arm64", "linux-amd64", "linux-arm64"])
          and (.name as $name | .download.version as $v | .download.archives | all(.[];
            (.url | test("^https://[^ ]+$")
              and test("[-_/v]\($v | gsub("\\."; "\\."))[-_./]") and test("\\.(tgz|tar\\.gz|zip)$"))
            and (.member | test("^([^/ ]+/)*\($name)$"))
            and (.sha256 | test("^[0-9a-f]{64}$"))))))
      else
        # A pin, a min, or both, the min then no higher than the pin.
        ([has("pin"), has("min")] | any)
        and all(.pin // empty, .min // empty; test("^[0-9]+(\\.[0-9]+)+"))
        and ((has("pin") and has("min") | not) or ([.min, .pin] | map(split(".") | map(tonumber)) | .[0] <= .[1]))
        and (.source | type == "object" and length > 0 and (keys - ["arch", "macos"] == []))
      end)' "${1:-$LOCK}"
}

@test "tools.lock lists every tool of the spec once per OS, each with a version_cmd, a pattern, a pin or a min, and its sources" {
  lock_has_its_shape
  local os both=(claude node gh-axi chrome-devtools-axi chrome-devtools-mcp lavish-axi opencode bun
    treehouse comment-check no-mistakes rustup cargo-nextest sccache cargo-deny mongodump mongorestore mongoimport shellcheck uv uvx gitleaks op git jq tmux gh rsync docker docker-compose python bash go)
  local mac_only=(coreutils findutils gnu-sed grep flock) arch_only=(gcc make unzip)
  for os in arch macos; do
    local expected=("${both[@]}")
    if [[ $os == arch ]]; then expected+=("${arch_only[@]}"); else expected+=("${mac_only[@]}"); fi
    assert_equal "$(lock_tools "$os" | cut -f1 | sort)" "$(printf '%s\n' "${expected[@]}" | sort)"
  done
  # Pinned: the tools the bootstrap installs itself, op on Linux only; Claude Code and rustup, which
  # update themselves, only warn.
  assert_equal "$(jq -r '[.tools[] | select(.pin or .from) | .name] | join(" ")' "$LOCK")" \
    "claude node gh-axi chrome-devtools-axi chrome-devtools-mcp lavish-axi opencode bun treehouse comment-check no-mistakes rustup cargo-nextest sccache cargo-deny mongodump mongorestore mongoimport shellcheck uv uvx gitleaks op"
  # treehouse and comment-check are GitHub releases, each archive's checksum recorded;
  # no-mistakes is Daniel's fork, built at a commit past upstream's release (the next test holds its
  # version to both; the entry's note says which branch the pin follows), and keeps upstream's
  # release, which from = "release" would pin instead.
  assert_equal "$(jq -r '[.tools[] | select(.from) | "\(.name)=\(.from)"] | join(" ")' "$LOCK")" \
    "treehouse=release comment-check=release no-mistakes=fork mongodump=download mongorestore=download mongoimport=download shellcheck=download uv=download uvx=download gitleaks=download"
  # MongoDB's Database Tools ship every tool in one archive, and uv's release uv with uvx, so their
  # entries name the same archives and differ only in the member each takes from it.
  assert_equal "$(jq -r '[.tools[] | select(.from == "download")] | group_by(.download | del(.archives[].member))
    | map(map(.name) | sort | join("+")) | sort | join(" ")' "$LOCK")" "gitleaks mongodump+mongoimport+mongorestore shellcheck uv+uvx"
  assert_equal "$(jq -r '[.tools[] | select(.release) | "\(.name)=\(.release.repo)"] | join(" ")' "$LOCK")" \
    "treehouse=kunchenguid/treehouse comment-check=Chan-Software-Services/agent-team no-mistakes=kunchenguid/no-mistakes"
  assert_equal "$(jq -r '.tools[] | select(.fork) | "\(.name)=\(.fork.repo)"' "$LOCK")" "no-mistakes=Chan-Software-Services/no-mistakes"
  # The fork builds with Go (its go.mod's version) and make, from the OS packages.
  assert_equal "$(jq -r '[.tools[] | select(.name | IN("go", "make")) | "\(.name)>=\(.min):\(.source | keys | join(","))"] | join(" ")' "$LOCK")" \
    "go>=1.25.0:arch,macos make>=4.0:arch"
  # teamd's build compiles C (the ring crate), and a fresh Arch machine has no compiler;
  # macOS's is the Command Line Tools', which the bootstrap's preflight asks for.
  assert_equal "$(jq -r '[.tools[] | select(.name == "gcc") | "\(.name)>=\(.min):\(.source | keys | join(","))"] | join(" ")' "$LOCK")" \
    "gcc>=10.0.0:arch"
  assert_equal "$(jq -r '[.tools[] | select(.pin_mismatch) | "\(.name)=\(.pin_mismatch)"] | join(" ")' "$LOCK")" "claude=WARN rustup=WARN"
  # Claude Code also has a floor, the first version whose hooks honour onFailure, and rustup the
  # first whose toolchain install with no toolchain installs rust-toolchain.toml's.
  assert_equal "$(jq -r '[.tools[] | select(.pin and .min) | "\(.name)>=\(.min)"] | join(" ")' "$LOCK")" "claude>=2.1.295 rustup>=1.28.0"
  assert_equal "$(jq -r '.tools[] | select(.name == "docker-compose") | .min' "$LOCK")" 2.24.0
}

@test "a fork's version is git describe of its commit from upstream's release tag, so a half-bumped pin fails the lock's shape" {
  local lock=$BATS_TEST_TMPDIR/tools.lock commit version tag other
  commit=$(lock_of no-mistakes .fork.commit)
  version=$(lock_of no-mistakes .fork.version)
  tag=$(lock_of no-mistakes .release.tag)
  [[ $version == "${tag#v}-"+([0-9])"-g${commit:0:7}" ]]
  # Another commit, every digit of the lock's moved on by one, so it differs from it at each place.
  other=$(tr 0-9a-f 1-9a-f0 <<<"$commit")
  # The new commit and its version, consistently: the shape holds.
  jq --arg other "$other" '(.tools[] | select(.name == "no-mistakes")).fork |= (.commit = $other
    | .version = "\(.version | sub("-[0-9]+-g[0-9a-f]+$"; ""))-40-g\($other[:7])")' "$LOCK" >"$lock"
  lock_has_its_shape "$lock"
  # The commit changed without its version.
  jq --arg other "$other" '(.tools[] | select(.name == "no-mistakes")).fork.commit = $other' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
  # The version changed without its commit, or names another release than the lock's.
  jq --arg other "$other" '(.tools[] | select(.name == "no-mistakes")).fork.version |= sub("-g[0-9a-f]+$"; "-g\($other[:7])")' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
  jq '(.tools[] | select(.name == "no-mistakes")).release.tag = "v0.1.0"' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
  # A fork with no release to describe from.
  jq '(.tools[] | select(.name == "no-mistakes")) |= del(.release)' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
}

@test "on Arch with every tool at its version and everything set up, every line passes but the team home push line's warning" {
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(unpassed)" ""
  assert_contains "$(line_of 'team home push')" "WARN team home push: the worker login is off, "
  local expected
  expected=$(printf '%s\n' os; lock_tools arch | cut -f1 | sed 's/^/tool /'
    printf '%s\n' linger 'own user' docker 'docker veth' chrome servers machine 'team home' 'moved origins' 'moved origin conventioner' 'moved origin site' 'team home fetch' 'team home history' 'team home pack' 'team home login' 'git identity' 'git hooks' 'guard hooks' confine 'records hooks' 'claude login' 'github login' 'worker login' 'review app' 'merge queue' 'team home push' config plugins memory 'memory index' discord 'own settings' 1password
    secret_ids | sed 's/^/secret /'
    echo 'discord access'
    echo 'interview channel'
    echo 'assistant channel'
    printf '%s\n' gate-agent 'gate daemon' 'gate uv'
    printf '%s\n' "content scan owner's details" 'content scan conventioner' 'content scan site'
    echo records
    echo models
    echo drills
    echo 'trust team home'
    echo captures
    echo 'heavy runs'
    project_checks
    printf '%s\n' 'stack memory' clock hardware-clock zone lease heartbeat health 'quota model' resources tmp offline disk)
  assert_equal "$(checks)" "$expected"
  assert_equal "$(line_of os)" "PASS os: Arch Linux"
  assert_equal "$(line_of 'tool claude')" "PASS tool claude: $(lock_pin claude)"
  assert_equal "$(line_of 'tool jq')" "PASS tool jq: 1.8.1 (minimum 1.8.1)"
  assert_equal "$(line_of machine)" "PASS machine: home-pc"
  assert_equal "$(line_of 'team home')" "PASS team home: $TEAM_HOME, named by TEAM_HOME: a checkout of its own on dev, with an origin"
  assert_equal "$(line_of 'claude login')" "PASS claude login: signed in with a claude.ai account"
  assert_equal "$(line_of records)" "PASS records: the ledger meets its contract (0 lines), the registry passes (2 projects) and machine/secrets.md describes every enabled secret"
  assert_contains "$(line_of lease)" "PASS lease: held here, epoch 1"
  assert_equal "$(line_of heartbeat)" "PASS heartbeat: enabled, and this machine holds the lease"
  assert_equal "$(line_of disk)" "PASS disk: no Go build cache at ~/.cache/go-build; no Rust build output; 0 job tmps cleared today (0 MB)"
}

# on_macos enables the timers again, which restarts teamd since its PATH changes, and a second
# teamd is refused the home while the first still holds it.
@test "the fake systemd's restart starts teamd only once the old one is gone, so a slow stop leaves the heartbeat current" {
  local state=$HOME/.fake-systemd old instance tick
  instance=$(TEAM_HOME=$state/teamd-home teamd_test_instance)
  for ((tick = 0; tick < 200; tick++)); do
    if [[ -e $instance ]] && ! flock -n "$instance" true; then break; fi
    pause 0.05
  done
  old=$(<"$state/agent-team-teamd.service.MainPID")
  kill -STOP "$old"
  {
    pause 1
    kill -CONT "$old"
  } 3>&- &
  on_macos
  run -0 "$CODE_CHECKOUT/bin/team-timers" status --json
  assert_equal "$(jq .current <<<"$output")" true
}

@test "on macOS with every tool at its version, every line passes, Homebrew's included, but the confine and team home push lines' warnings" {
  on_macos
  tools_at macos
  run_bin -0 team-doctor
  # macOS has no Landlock, so its workers have no kernel layer (T265 decides macOS).
  assert_equal "$(unpassed)" "WARN confine: this machine has no Landlock (ABI 0), so its workers run on the text guard alone: the kernel holds neither a builder's removes nor a topic, planner or reviewer session's writes (bin/lib/confine.py); a planner's shell ran true, unconfined"
  local expected
  expected=$(printf '%s\n' os homebrew; lock_tools macos | cut -f1 | sed 's/^/tool /'
    printf '%s\n' 'own user' docker chrome servers machine 'team home' 'moved origins' 'moved origin conventioner' 'moved origin site' 'team home fetch' 'team home history' 'team home pack' 'team home login' 'git identity' 'git hooks' 'guard hooks' confine 'records hooks' 'claude login' 'github login' 'worker login' 'review app' 'merge queue' 'team home push' config plugins memory 'memory index' discord 'own settings' 1password
    secret_ids | sed 's/^/secret /'
    echo 'discord access'
    echo 'interview channel'
    echo 'assistant channel'
    printf '%s\n' gate-agent 'gate daemon' 'gate uv'
    printf '%s\n' "content scan owner's details" 'content scan conventioner' 'content scan site'
    echo records
    echo models
    echo drills
    echo 'trust team home'
    echo captures
    echo 'heavy runs'
    project_checks
    printf '%s\n' 'stack memory' clock zone lease heartbeat health 'quota model' resources power tmp offline disk)
  assert_equal "$(checks)" "$expected"
  assert_equal "$(line_of os)" "PASS os: macOS"
}

@test "on Arch each missing tool fails its line with its Arch install command" {
  every_tool_fails arch -
  assert_equal "$(line_of 'tool jq')" "FAIL tool jq: not installed; fix: sudo pacman -S --needed jq"
}

@test "on Arch each tool below its minimum or off its pin fails its line, Claude Code's below its minimum too" {
  local bun claude
  bun=$(lock_pin bun)
  claude=$(lock_pin claude)
  every_tool_fails arch 0.0.1
  assert_equal "$(line_of 'tool git')" "FAIL tool git: 0.0.1, below the minimum 2.40.0; fix: sudo pacman -S --needed git"
  assert_equal "$(line_of 'tool bun')" "FAIL tool bun: 0.0.1, not the pinned $bun; fix: curl -fsSL https://bun.sh/install | bash -s bun-v$bun"
  assert_equal "$(line_of 'tool claude')" "FAIL tool claude: 0.0.1, below the minimum 2.1.295; fix: curl -fsSL https://claude.ai/install.sh | bash -s $claude"
}

@test "Claude Code below 2.1.295, whose hooks ignore onFailure, fails its line; at it, off the pin only warns" {
  local claude fix
  claude=$(lock_pin claude)
  fix="curl -fsSL https://claude.ai/install.sh | bash -s $claude"
  only_checks 030-tools.sh
  tools_at arch
  answer "claude --version" "2.1.294 (Claude Code)"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool claude')" "FAIL tool claude: 2.1.294, below the minimum 2.1.295; fix: $fix"
  answer "claude --version" "2.1.295 (Claude Code)"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'tool claude')" "WARN tool claude: 2.1.295, not the pinned $claude; fix: $fix"
  answer "claude --version" "$claude (Claude Code)"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'tool claude')" "PASS tool claude: $claude"
}

@test "a GitHub release's fix downloads this machine's archive and checks its recorded SHA-256 before unpacking it" {
  only_checks 030-tools.sh
  local sha tag
  tag=$(lock_of treehouse .release.tag)
  every_tool_fails arch -
  sha=$(lock_of treehouse '.release.sha256["linux-amd64"]')
  assert_equal "$(line_of 'tool treehouse')" "FAIL tool treehouse: not installed; fix: f=\$(mktemp) && curl --retry 5 --retry-all-errors --speed-limit 1 --speed-time 60 -fsSLo \"\$f\" https://github.com/kunchenguid/treehouse/releases/download/$tag/treehouse-$tag-linux-amd64.tar.gz && echo \"$sha  \$f\" | sha256sum -c - && sudo mkdir -p /usr/local/bin && sudo tar -xzf \"\$f\" -C /usr/local/bin treehouse && rm -f \"\$f\""

  # An Intel Mac gets its own archive, checked with macOS's shasum.
  on_macos
  echo x86_64 >"$STUB_FIXTURES/uname-m.out"
  tools_at macos 0.0.1
  run_bin -1 team-doctor
  sha=$(lock_of treehouse '.release.sha256["darwin-amd64"]')
  assert_equal "$(line_of 'tool treehouse')" "FAIL tool treehouse: 0.0.1, not the pinned ${tag#v}; fix: f=\$(mktemp) && curl --retry 5 --retry-all-errors --speed-limit 1 --speed-time 60 -fsSLo \"\$f\" https://github.com/kunchenguid/treehouse/releases/download/$tag/treehouse-$tag-darwin-amd64.tar.gz && echo \"$sha  \$f\" | shasum -a 256 -c && mkdir -p ~/.local/bin && tar -xzf \"\$f\" -C ~/.local/bin treehouse && rm -f \"\$f\""
}

@test "a release tag that begins with the tool's name loses it in the pin and not twice in the archive's name, and release_install gives that tool's one command" {
  local tag command os machine platform check pattern
  tag=$(lock_of comment-check .release.tag)
  [[ $tag == comment-check-v+([0-9.]) ]]
  while IFS='|' read -r os machine platform check; do
    command=$(release_fix comment-check "$platform" "$check")
    assert_contains "$command" "/releases/download/$tag/$tag-$platform.tar.gz "
    run -0 jq -L "$REPO_ROOT/bin/lib" -r --arg os "$os" --arg machine "$machine" \
      'include "tools"; tools_for($os; $machine) | select(.name == "comment-check") | .pin, .source' "$LOCK"
    assert_equal "$output" "${tag#comment-check-v}"$'\n'"$command"
    run -0 jq -L "$REPO_ROOT/bin/lib" -r --arg os "$os" --arg machine "$machine" \
      'include "tools"; release_install("comment-check"; $os; $machine)' "$LOCK"
    assert_equal "$output" "$command"
  done <<'MACHINES'
arch|x86_64|linux-amd64|sha256sum -c -
macos|arm64|darwin-arm64|shasum -a 256 -c
MACHINES
  # The binary's own version line.
  pattern=$(lock_of comment-check .version_pattern)
  [[ 'comment-check 0.1.0' =~ $pattern ]]
  assert_equal "${BASH_REMATCH[1]}" 0.1.0
}

@test "a machine type the lock records no archive for gets a fix that says so" {
  only_checks 030-tools.sh
  local tag
  tag=$(lock_of treehouse .release.tag)
  echo aarch64 >"$STUB_FIXTURES/uname-m.out"
  tools_at arch
  answer "treehouse --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool treehouse')" "FAIL tool treehouse: not installed; fix: bin/lib/tools.lock records no linux-arm64 archive of treehouse $tag; see https://github.com/kunchenguid/treehouse/releases/tag/$tag"
}

@test "no-mistakes is built from Daniel's fork at its pinned commit, on Arch and macOS alike" {
  only_checks 030-tools.sh
  local fix
  fix='d=$(mktemp -d) && git clone -q -c core.abbrev=7 https://github.com/Chan-Software-Services/no-mistakes "$d" && git -C "$d" checkout -q '$(lock_of no-mistakes .fork.commit)' && make -C "$d" build && mkdir -p ~/.no-mistakes/bin && install -m 755 "$d/bin/no-mistakes" ~/.no-mistakes/bin/no-mistakes && rm -rf "$d"'
  every_tool_fails arch -
  assert_equal "$(line_of 'tool no-mistakes')" "FAIL tool no-mistakes: not installed; fix: $fix"
  assert_equal "$(line_of 'tool go')" "FAIL tool go: not installed; fix: sudo pacman -S --needed go"
  assert_equal "$(line_of 'tool make')" "FAIL tool make: not installed; fix: sudo pacman -S --needed make"
  # The build of an older commit (the fork's v1.37.0 build) is off the pin.
  tools_at arch
  answer "no-mistakes --version" "no-mistakes version v1.37.0-4-g389716a (389716a) 2026-07-14T22:29:23Z"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool no-mistakes')" "FAIL tool no-mistakes: 1.37.0-4-g389716a, not the pinned $(lock_pin no-mistakes); fix: $fix"

  on_macos
  tools_at macos
  answer "no-mistakes --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool no-mistakes')" "FAIL tool no-mistakes: not installed; fix: $fix"
  assert_equal "$(line_of 'tool go')" "PASS tool go: 1.25.0 (minimum 1.25.0)"
  [[ -z $(line_of 'tool make') ]]
}

@test "from = release pins upstream's release instead of the fork, a one-line change in tools.lock" {
  local lock=$BATS_TEST_TMPDIR/tools.lock line sha tag
  jq '(.tools[] | select(.name == "no-mistakes")).from = "release"' "$LOCK" >"$lock"
  assert_equal "$(diff "$LOCK" "$lock" | grep -c '^[<>]')" 2
  sha=$(lock_of no-mistakes '.release.sha256["linux-amd64"]')
  tag=$(lock_of no-mistakes .release.tag)
  line=$(jq -L "$REPO_ROOT/bin/lib" -r --arg os arch --arg machine x86_64 \
    'include "tools"; tools_for($os; $machine) | select(.name == "no-mistakes") | "\(.pin)\t\(.source)"' "$lock")
  assert_equal "$line" "${tag#v}	f=\$(mktemp) && curl --retry 5 --retry-all-errors --speed-limit 1 --speed-time 60 -fsSLo \"\$f\" https://github.com/kunchenguid/no-mistakes/releases/download/$tag/no-mistakes-$tag-linux-amd64.tar.gz && echo \"$sha  \$f\" | sha256sum -c - && mkdir -p ~/.no-mistakes/bin && tar -xzf \"\$f\" -C ~/.no-mistakes/bin no-mistakes && rm -f \"\$f\""
  # The other tools resolve exactly as before.
  assert_equal "$(jq -L "$REPO_ROOT/bin/lib" -c --arg os arch --arg machine x86_64 'include "tools"; tools_for($os; $machine) | select(.name != "no-mistakes")' "$lock")" \
    "$(jq -L "$REPO_ROOT/bin/lib" -c --arg os arch --arg machine x86_64 'include "tools"; tools_for($os; $machine) | select(.name != "no-mistakes")' "$LOCK")"
}

@test "the Rust tools install into ~/.cargo/bin with no sudo, each checking its recorded SHA-256 before anything runs or is unpacked" {
  local os name source check before after
  for os in arch macos; do
    if [[ $os == arch ]]; then check='sha256sum -c -'; else check='shasum -a 256 -c'; fi
    for name in rustup cargo-nextest sccache cargo-deny; do
      source=$(lock_of "$name" ".source.$os")
      [[ $source != *sudo* ]] || { echo "$name on $os: $source" >&2; return 1; }
      # shellcheck disable=SC2088 # the lock's ~, written as the lock writes it
      assert_equal "$(lock_of "$name" ".path.$os")" '~/.cargo/bin'
      # One check, of a recorded SHA-256, and nothing unpacked or run before it.
      assert_equal "$(grep -o -F -- "$check" <<<"$source" | wc -l)" 1
      before=${source%%"$check"*} after=${source#*"$check"}
      [[ $before =~ echo\ \"[0-9a-f]{64}\ \  ]] || { echo "$name on $os: no SHA-256 before $check: $source" >&2; return 1; }
      [[ $before != *tar\ * && $before != *chmod* && $before != *-y\ * ]] || { echo "$name on $os: acts before its check: $source" >&2; return 1; }
      [[ $after == *'~/.cargo/bin'* || $after == *'rustup-init" -y --no-modify-path --default-toolchain none --profile minimal'* ]] ||
        { echo "$name on $os: $source" >&2; return 1; }
    done
  done
  # rustup-init installs only when it is named so, and the toolchain is rust-toolchain.toml's.
  assert_contains "$(lock_of rustup .source.arch)" '/rustup/archive/1.29.3/x86_64-unknown-linux-gnu/rustup-init && '
  assert_contains "$(lock_of rustup .source.macos)" '/rustup/archive/1.29.3/aarch64-apple-darwin/rustup-init && '
  # The library puts ~/.cargo/bin on PATH, before the system's /usr/bin/cargo.
  jq -L "$REPO_ROOT/bin/lib" -r --arg os arch --arg home "$HOME" --arg nvm "$HOME/.nvm" --arg brew '' --arg root '' \
    'include "tools"; tool_dirs($os; $home; $nvm; $brew; $root)' "$LOCK" | grep -qxF "$HOME/.cargo/bin"
}

# The channel rust-toolchain.toml pins.
rust_channel() {
  sed -n 's/^channel = "\(.*\)"$/\1/p' "$REPO_ROOT/rust-toolchain.toml"
}

# rustup lists the pinned toolchain's installed components as <component>... (default the four
# rust-toolchain.toml names), each with the host's target as rustup prints it, rust-src without.
rust_components() {
  local channel component lines=(cargo-x86_64-unknown-linux-gnu rust-std-x86_64-unknown-linux-gnu rustc-x86_64-unknown-linux-gnu)
  channel=$(rust_channel)
  (($#)) || set -- rustfmt clippy rust-analyzer rust-src
  for component; do
    if [[ $component == rust-src ]]; then lines+=(rust-src); else lines+=("$component-x86_64-unknown-linux-gnu"); fi
  done
  answer "rustup component list --installed --toolchain $channel" "$(printf '%s\n' "${lines[@]}" | sort)"
}

# The code checkout holds rust-toolchain.toml, rustup has its toolchain with every component, and
# cargo is rustup's proxy in ~/.cargo/bin, as rustup-init leaves it.
rust_toolchain() {
  cp "$REPO_ROOT/rust-toolchain.toml" "$CODE_CHECKOUT/"
  answer "rustup toolchain list" "stable-x86_64-unknown-linux-gnu (default)
$(rust_channel)-x86_64-unknown-linux-gnu (active)"
  rust_components
  mkdir -p "$HOME/.cargo/bin"
  ln "$(shared rust-cargo-proxy <<<'#!/bin/sh')" "$HOME/.cargo/bin/cargo"
}

@test "tool rust-toolchain passes with rust-toolchain.toml's toolchain and its four components, cargo being rustup's in ~/.cargo/bin" {
  only_checks 035-rust.sh
  tools_at arch
  rust_toolchain
  run_bin -0 team-doctor
  assert_equal "$output" "PASS os: Arch Linux
PASS tool rust-toolchain: $(rust_channel) with clippy, rust-analyzer, rust-src, rustfmt"
}

@test "tool rust-toolchain fails without rustup, without the toolchain or lacking a component, its fix rustup toolchain install in the code checkout" {
  local channel fix
  channel=$(rust_channel)
  fix="cd $CODE_CHECKOUT && rustup toolchain install"
  only_checks 035-rust.sh
  tools_at arch
  rust_toolchain
  answer "rustup toolchain list"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool rust-toolchain')" "FAIL tool rust-toolchain: rustup is not installed; fix: $fix"
  # Another toolchain, a longer version starting with the same digits, or none.
  answer "rustup toolchain list" "stable-x86_64-unknown-linux-gnu (default)
${channel}0-x86_64-unknown-linux-gnu"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool rust-toolchain')" "FAIL tool rust-toolchain: $channel is not installed; fix: $fix"
  answer "rustup toolchain list" "no installed toolchains"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool rust-toolchain')" "FAIL tool rust-toolchain: $channel is not installed; fix: $fix"
  answer "rustup toolchain list" "$channel-x86_64-unknown-linux-gnu (active)"
  rust_components rustfmt rust-analyzer
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool rust-toolchain')" "FAIL tool rust-toolchain: $channel lacks clippy, rust-src; fix: $fix"
  # The code checkout under HOME is named by ~, as on a machine.
  mv "$CODE_CHECKOUT" "$HOME/agent-team"
  CODE_CHECKOUT=$HOME/agent-team run_bin -1 team-doctor
  assert_equal "$(line_of 'tool rust-toolchain')" "FAIL tool rust-toolchain: $channel lacks clippy, rust-src; fix: cd ~/agent-team && rustup toolchain install"
}

@test "tool rust-toolchain fails while cargo is another than rustup's in ~/.cargo/bin, its fix the lock's rustup install" {
  only_checks 035-rust.sh
  tools_at arch
  rust_toolchain
  rm "$HOME/.cargo/bin/cargo"
  # The system's cargo, first on PATH once ~/.cargo/bin has none.
  tool_stub cargo
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool rust-toolchain')" "FAIL tool rust-toolchain: cargo is $TOOL_STUBS/cargo, not ~/.cargo/bin/cargo; fix: $(lock_of rustup .source.arch)"
}

@test "tool rust-toolchain names rustup's last error line when its toolchain list fails, and its 30 s bound" {
  local fix
  fix="cd $CODE_CHECKOUT && rustup toolchain install"
  only_checks 035-rust.sh
  tools_at arch
  rust_toolchain
  printf '%s\n' 'echo "info: reading settings" >&2' \
    "echo \"error: could not parse settings file: '\$HOME/.rustup/settings.toml': invalid TOML\" >&2" 'exit 1' \
    >"$TOOL_ANSWERS/rustup/toolchain_list.sh"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool rust-toolchain')" "FAIL tool rust-toolchain: \`rustup toolchain list\` failed (\"error: could not parse settings file: '~/.rustup/settings.toml': invalid TOML\"); fix: $fix"
  # No error text: the exit code alone.
  printf '%s\n' 'exit 3' >"$TOOL_ANSWERS/rustup/toolchain_list.sh"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool rust-toolchain')" "FAIL tool rust-toolchain: \`rustup toolchain list\` failed (exit 3); fix: $fix"
  # Stopped at its 30 s, as timeout ends it.
  printf '%s\n' 'exit 124' >"$TOOL_ANSWERS/rustup/toolchain_list.sh"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool rust-toolchain')" "FAIL tool rust-toolchain: \`rustup toolchain list\` did not answer within 30 s; fix: $fix"
}

@test "the tool probes run with RUSTUP_AUTO_INSTALL=0, so rustup --version in a checkout with rust-toolchain.toml installs nothing" {
  only_checks 030-tools.sh
  tools_at arch
  cp "$REPO_ROOT/rust-toolchain.toml" "$CODE_CHECKOUT/"
  # rustup --version logs what rustup would read to choose to install the toolchain.
  printf '%s\n' "printf '%s %s\n' \"\${RUSTUP_AUTO_INSTALL-unset}\" \"\$PWD\" >>\"\$STUB_FIXTURES/rustup-version.log\"" \
    "printf 'rustup %s (0000000000 2026-11-04)\n' $(lock_pin rustup)" >"$TOOL_ANSWERS/rustup/--version.sh"
  cd "$CODE_CHECKOUT"
  run_bin team-doctor
  assert_equal "$(line_of 'tool rustup')" "PASS tool rustup: $(lock_pin rustup)"
  assert_equal "$(cat "$STUB_FIXTURES/rustup-version.log")" "0 $CODE_CHECKOUT"
}

@test "no rust-toolchain.toml in the code checkout gives no tool rust-toolchain line" {
  only_checks 035-rust.sh
  tools_at arch
  answer "rustup toolchain list"
  run_bin -0 team-doctor
  assert_equal "$output" "PASS os: Arch Linux"
}

@test "a download's version is in every archive's file name, so a half-bumped pin fails the lock's shape" {
  local lock=$BATS_TEST_TMPDIR/tools.lock
  [[ $(lock_of mongodump '.download.archives["linux-amd64"].url') == */mongodb-database-tools-ubuntu2404-x86_64-$(lock_pin mongodump).tgz ]]
  # The version bumped without its archives, or one archive without the others.
  jq '(.tools[] | select(.name == "mongodump")).download.version = "100.21.0"' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
  jq '(.tools[] | select(.name == "mongodump")).download.archives["linux-arm64"].url |= sub("100\\.20\\.1"; "100.21.0")' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
  # A platform dropped, a checksum cut short, an archive that is neither a tarball nor a .zip, a
  # member that is another tool's binary.
  jq '(.tools[] | select(.name == "mongodump")).download.archives |= del(.["darwin-amd64"])' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
  jq '(.tools[] | select(.name == "mongodump")).download.archives["linux-amd64"].sha256 |= .[1:]' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
  jq '(.tools[] | select(.name == "mongodump")).download.archives["linux-amd64"].url |= sub("\\.tgz$"; ".deb")' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
  jq '(.tools[] | select(.name == "uvx")).download.archives["linux-amd64"].member |= sub("uvx$"; "uv")' "$LOCK" >"$lock"
  run -1 lock_has_its_shape "$lock"
}

@test "a download's fix fetches this machine's archive, checks its SHA-256 and installs only the tool's binary into ~/.local/bin, on each OS and CPU" {
  only_checks 030-tools.sh
  local name
  every_tool_fails arch -
  for name in mongodump mongorestore mongoimport shellcheck uv uvx gitleaks; do
    assert_equal "$(line_of "tool $name")" "FAIL tool $name: not installed; fix: $(download_fix "$name" linux-amd64 'sha256sum -c -' tar)"
  done
  # An ARM Linux, then each Mac, gets its own archive; a Mac's is a .zip, checked with shasum.
  echo aarch64 >"$STUB_FIXTURES/uname-m.out"
  tools_at arch
  answer "mongodump --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool mongodump')" "FAIL tool mongodump: not installed; fix: $(download_fix mongodump linux-arm64 'sha256sum -c -' tar)"
  assert_equal "$(line_of 'tool mongorestore')" "PASS tool mongorestore: $(lock_pin mongorestore)"
  on_macos
  tools_at macos
  answer "mongorestore --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool mongorestore')" "FAIL tool mongorestore: not installed; fix: $(download_fix mongorestore darwin-arm64 'shasum -a 256 -c' unzip)"
  echo x86_64 >"$STUB_FIXTURES/uname-m.out"
  tools_at macos
  answer "mongodump --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool mongodump')" "FAIL tool mongodump: not installed; fix: $(download_fix mongodump darwin-amd64 'shasum -a 256 -c' unzip)"
}

@test "a download off its pin fails with the same fix, and a machine type with no archive gets a line naming the release index" {
  only_checks 030-tools.sh
  local pin
  pin=$(lock_pin mongodump)
  tools_at arch
  answer "mongodump --version" $'mongodump version: 100.9.4\ngit version: 0000000\nGo version: go1.21.0'
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool mongodump')" "FAIL tool mongodump: 100.9.4, not the pinned $pin; fix: $(download_fix mongodump linux-amd64 'sha256sum -c -' tar)"
  assert_equal "$(line_of 'tool mongorestore')" "PASS tool mongorestore: $pin"
  # Only its git version line: no version of its own.
  answer "mongodump --version" "git version: 99fd6bc7140e31e0287a9b4ef7e03194d834c7f0"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool mongodump')" "FAIL tool mongodump: \`mongodump --version\` printed no version; fix: $(download_fix mongodump linux-amd64 'sha256sum -c -' tar)"

  echo riscv64 >"$STUB_FIXTURES/uname-m.out"
  tools_at arch
  answer "mongodump --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool mongodump')" "FAIL tool mongodump: not installed; fix: bin/lib/tools.lock records no linux-riscv64 archive of mongodump $pin; see https://downloads.mongodb.org/tools/db/full.json"
}

@test "a download's fix, run, installs only the member its lock records as an executable, and nothing from an archive whose SHA-256 does not match" {
  local name member lock=$BATS_TEST_TMPDIR/tools.lock fix
  # curl serves $ARCHIVE to the file the fix names (-fsSLo <file> <url>).
  stub_script curl <<'EOF'
while [[ $1 != -fsSLo ]]; do shift; done
cp "$ARCHIVE" "$2"
EOF
  for name in shellcheck uv uvx gitleaks; do
    member=$(lock_of "$name" '.download.archives["linux-amd64"].member')
    local src=$BATS_TEST_TMPDIR/$name-src bin=$BATS_TEST_TMPDIR/$name-home/.local/bin
    mkdir -p "$src/$(dirname "$member")"
    printf '#!/bin/sh\necho %s\n' "$name" >"$src/$member"
    echo readme >"$src/README.md"
    tar -czf "$src.tar.gz" -C "$src" "$member" README.md
    export ARCHIVE=$src.tar.gz
    # The lock's own checksum is the publisher's archive's, not this one's.
    fix=$(jq -L "$CODE_CHECKOUT/bin/lib" -r --arg name "$name" 'include "tools"; download_install($name; "arch"; "x86_64")' "$LOCK")
    HOME=$BATS_TEST_TMPDIR/$name-home run -1 bash -c "$fix"
    [ ! -e "$bin/$name" ]
    jq --arg name "$name" --arg sha "$(sha256sum "$src.tar.gz" | cut -d' ' -f1)" \
      '(.tools[] | select(.name == $name)).download.archives["linux-amd64"].sha256 = $sha' "$LOCK" >"$lock"
    fix=$(jq -L "$CODE_CHECKOUT/bin/lib" -r --arg name "$name" 'include "tools"; download_install($name; "arch"; "x86_64")' "$lock")
    HOME=$BATS_TEST_TMPDIR/$name-home run -0 bash -c "$fix"
    assert_equal "$(ls "$bin")" "$name"
    assert_equal "$("$bin/$name")" "$name"
  done
}

@test "on macOS each missing tool fails its line with its Homebrew or install command" {
  on_macos
  every_tool_fails macos -
  assert_equal "$(line_of 'tool gnu-sed')" "FAIL tool gnu-sed: not installed; fix: brew install gnu-sed"
}

@test "on macOS each old tool fails its line with its Homebrew or install command" {
  on_macos
  every_tool_fails macos 0.0.1
  assert_equal "$(line_of 'tool coreutils')" "FAIL tool coreutils: 0.0, below the minimum 9.0; fix: brew install coreutils"
}

@test "one old tool fails only its own line; a version it cannot read fails too" {
  only_checks 030-tools.sh
  tools_at arch
  answer "jq --version" "jq-1.6"
  # The whole doctor, since the assertion reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(unpassed)" "FAIL tool jq: 1.6, below the minimum 1.8.1; fix: sudo pacman -S --needed jq"

  answer "tmux -V" "tmux next-3.9"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool tmux')" 'FAIL tool tmux: `tmux -V` printed no version; fix: sudo pacman -S --needed tmux'
}

@test "every tool's version command starts before any is read, so one that hangs fails only its own line, in its place" {
  local first first_cmd first_source last last_cmd answer
  tools_at arch
  IFS=$'\t' read -r first first_cmd _ first_source < <(lock_tools arch | head -n 1)
  IFS=$'\t' read -r last last_cmd _ < <(lock_tools arch | tail -n 1)
  # The last tool's version command marks that it started, then answers as before.
  answer=$TOOL_ANSWERS/$last/${last_cmd#* }
  answer=${answer// /_}
  printf '%s\n' 'touch "$STUB_FIXTURES/last-started"' "cat $(printf '%q' "$answer")" >"$answer.sh"
  # The first tool's hangs until the last tool's has started, then ends as timeout ends a call it
  # stopped at its 30 s; had the doctor waited for it before starting the next, it would end
  # after 20 s with no version. Every other call goes to the real timeout.
  mkdir "$BATS_TEST_TMPDIR/first"
  ln "$(shared hanging-timeout <<'EOF'
#!/usr/bin/env bash
if [[ $1 == 30 && ${*:2} == "$HANG_CMD" ]]; then
  for _ in {1..200}; do
    [[ ! -e $STUB_FIXTURES/last-started ]] || exit 124
    sleep 0.1
  done
  exit 1
fi
exec "$(type -P -a timeout | grep -vxF "$0" | head -n 1)" "$@"
EOF
)" "$BATS_TEST_TMPDIR/first/timeout"
  HANG_CMD=$first_cmd TEAM_PATH_FIRST=$BATS_TEST_TMPDIR/first run_bin -1 team-doctor
  assert_equal "$(unpassed)" \
    "FAIL tool $first: \`$first_cmd\` did not answer within 30 s; fix: $first_source"
  # The tool lines keep the lock's order.
  assert_equal "$(sed -nE 's/^(PASS|WARN|FAIL) tool ([^:]+):.*/\2/p' <<<"$output")" "$(lock_tools arch | cut -f1)"
}

@test "macOS without the GNU tools: the Homebrew line fails with the brew install line, and the doctor goes on" {
  # The whole doctor, since the lease line shows every check before it ran to its end without them.
  on_macos
  tools_at macos
  rm -r "${HOMEBREW_PREFIX:?}/opt/gnu-sed" "${HOMEBREW_PREFIX:?}/opt/flock"
  run_bin -1 team-doctor
  assert_equal "$(line_of homebrew)" 'FAIL homebrew: missing Homebrew packages: gnu-sed flock; fix: run `brew install gnu-sed flock`'
  assert_equal "$(line_of machine)" "PASS machine: home-pc"
  # team lease refuses without them.
  assert_contains "$(line_of lease)" "FAIL lease: missing Homebrew packages: gnu-sed flock"
  assert_equal "$(line_of 'heavy runs')" "WARN heavy runs: \`team-heavy status\` did not answer: missing Homebrew packages: gnu-sed flock; run \`brew install gnu-sed flock\`; fix: fix what it names, then run team-doctor again"
}

@test "an OS other than Arch or macOS fails, and its tools go unchecked; an Arch derivative passes" {
  only_checks 010-os.sh 030-tools.sh 070-machine.sh
  tools_at arch
  printf '%s\n' 'PRETTY_NAME="Ubuntu 24.04.3 LTS"' 'ID=ubuntu' 'ID_LIKE=debian' >"$TEAM_OS_RELEASE"
  run_bin -1 team-doctor
  assert_equal "$(line_of os)" "FAIL os: Ubuntu 24.04.3 LTS is neither Arch Linux nor macOS, so no tool is checked; fix: run the team on Arch Linux or macOS"
  assert_equal "$(checks | grep -c '^tool ')" 0
  assert_equal "$(line_of machine)" "PASS machine: home-pc"

  printf '%s\n' 'PRETTY_NAME="EndeavourOS"' 'ID="endeavouros"' 'ID_LIKE="arch"' >"$TEAM_OS_RELEASE"
  run_bin -0 team-doctor
  assert_equal "$(line_of os)" "PASS os: EndeavourOS, an Arch Linux"

  stub_reply uname FreeBSD
  run_bin -1 team-doctor
  assert_equal "$(line_of os)" "FAIL os: FreeBSD is neither Arch Linux nor macOS, so no tool is checked; fix: run the team on Arch Linux or macOS"
}

# version_command <dir> <name> <output>: <dir>/<name> answers --version with <output> and hands
# every other call to the real command, as an installed tool would.
version_command() {
  mkdir -p "$1"
  cat >"$1/$2" <<SH
#!$(command -v bash)
if [[ \$* == --version ]]; then echo '$3'; exit 0; fi
exec "\$(PATH=\$REAL_PATH command -v $2)" "\$@"
SH
  chmod +x "$1/$2"
}

@test "a plain doctor and the bootstrap's check give one verdict: the pinned Node in nvm's directory beats another node first on PATH" {
  tools_at arch
  rm "$TOOL_STUBS/node"
  # The shell's PATH starts with another Node; the pinned one is only in nvm's directory.
  local other=$BATS_TEST_TMPDIR/other-node node
  node=$(lock_pin node)
  version_command "$other" node v0.1.0
  version_command "$HOME/.nvm/versions/node/v$node/bin" node "v$node"
  PATH=$other:$PATH run_bin -0 team-doctor
  assert_equal "$(line_of 'tool node')" "PASS tool node: $node"
  PATH=$other:$PATH run_bin -0 team-bootstrap --stage check
  [[ $output != *"tool node"* ]]
}

@test "on macOS python3 is Homebrew's pinned Python before an older one first on PATH, and its line says which it found" {
  only_checks 030-tools.sh
  on_macos
  tools_at macos
  rm "$TOOL_STUBS/python3"
  local old=$BATS_TEST_TMPDIR/system-python brewed=$HOMEBREW_PREFIX/opt/python@3.12/libexec/bin
  version_command "$old" python3 "Python 3.9.6"
  PATH=$old:$PATH run_bin team-doctor
  assert_equal "$(line_of 'tool python')" "FAIL tool python: 3.9.6 at $old/python3, below the minimum 3.11.0; fix: brew install python@3.12"
  version_command "$brewed" python3 "Python 3.12.4"
  PATH=$old:$PATH run_bin team-doctor
  assert_equal "$(line_of 'tool python')" "PASS tool python: 3.12.4 at $brewed/python3 (minimum 3.11.0)"
}

# What lavish-axi prints, on stderr, when Node starts in a directory that no longer exists (report
# F5): only Node's version, in its install path.
lavish_crash="node:internal/bootstrap/switches/does_own_process_state:142
    cachedCwd = rawMethods.cwd();
                           ^

Error: ENOENT: no such file or directory, uv_cwd
    at process.wrappedCwd [as cwd] (node:internal/bootstrap/switches/does_own_process_state:142:28)
    at Object.<anonymous> (/Users/danielchan/.nvm/versions/node/v22.19.0/lib/node_modules/lavish-axi/node_modules/depd/index.js:23:24)"

@test "a version command that prints only another tool's version printed no version" {
  only_checks 030-tools.sh
  local lavish
  lavish=$(lock_pin lavish-axi)
  tools_at arch
  answer "lavish-axi --version" "$lavish_crash"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool lavish-axi')" \
    "FAIL tool lavish-axi: \`lavish-axi --version\` printed no version; fix: npm install -g lavish-axi@$lavish"
  # A line before the version, a warning say, does not hide it.
  answer "lavish-axi --version" "(node:4242) Warning: something is deprecated
$lavish"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'tool lavish-axi')" "PASS tool lavish-axi: $lavish"
}

@test "every version pattern starts at a line's start or names its tool, so another tool's version is never read as its own" {
  jq -e '.tools | all(.[]; .version_pattern | startswith("^") or test("[A-Za-z]"))' "$LOCK"
}

@test "a doctor started in a directory that no longer exists says so, runs from HOME and passes" {
  tools_at arch
  # Claude Code and the Node tools fail without a working directory, as on the laptop.
  local gone=$BATS_TEST_TMPDIR/load-check-wt claude lavish
  claude=$(lock_pin claude)
  lavish=$(lock_pin lavish-axi)
  printf '%s\n' "if [[ \$PWD -ef . ]]; then echo '$claude (Claude Code)'; else" \
    "  echo \"error: The current working directory was deleted, so that command didn't work.\" >&2; exit 1; fi" \
    >"$TOOL_ANSWERS/claude/--version.sh"
  printf '%s\n' "if [[ \$PWD -ef . ]]; then echo $lavish; else cat >&2 <<'CRASH'" "$lavish_crash" CRASH \
    'exit 1; fi' >"$TOOL_ANSWERS/lavish-axi/--version.sh"
  rm "$TOOL_ANSWERS/claude/--version" "$TOOL_ANSWERS/lavish-axi/--version"
  mkdir "$gone"
  guard_sandbox
  run -0 --separate-stderr bash -c 'cd "$1" && rmdir "$1" && exec "$2"' gone "$gone" "$CODE_CHECKOUT/bin/team-doctor"
  assert_contains "$stderr" "team-doctor: the current directory no longer exists; running from ~"
  assert_equal "$(line_of 'tool claude')" "PASS tool claude: $claude"
  assert_equal "$(line_of 'tool lavish-axi')" "PASS tool lavish-axi: $lavish"
  assert_equal "$(unpassed)" ""
}
