#!/usr/bin/env bats
# shellcheck disable=SC2153 # LOCK and the other globals are helpers/doctor.bash's
# team-doctor: one PASS, WARN or FAIL line per thing this machine needs, on the machine
# tests/helpers/doctor.bash builds: every tool a version stub, the OS a stubbed uname.
# This file: the docker, docker veth, chrome, power, 1password, secret, discord access, interview
# channel, assistant channel, gate-agent, gate uv and records lines.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
}

# docker info fails as the CLI does when it cannot reach the daemon: daemon_refuses <stderr line>
daemon_refuses() {
  printf 'echo %q >&2\nexit 1\n' "$1" \
    >"$TOOL_ANSWERS/docker/info_--format_{{.ServerVersion}}_{{.SecurityOptions}}.sh"
}

# The account is in <group>..., which is all the doctor's `own-user admin` asks about.
in_groups() {
  stub_command id
  stub_script id <<EOF
case \$* in
  -nG | '-nG '*) echo "$*" ;;
  *) exec /usr/bin/id "\$@" ;;
esac
EOF
}

@test "the docker line fails while the daemon does not answer this user, with Daniel's step for the OS" {
  only_checks 040-docker.sh
  tools_at arch
  in_groups team wheel
  run_bin -0 team-doctor
  assert_equal "$(line_of docker)" "PASS docker: the Docker daemon answers (server 28.3.3)"
  daemon_refuses "permission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock: Get \"http://%2Fvar%2Frun%2Fdocker.sock/v1.51/info\": dial unix /var/run/docker.sock: connect: permission denied"
  # The whole doctor, since the next assertion reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  # An administrator's account is warned about on the own user line, which is not docker's.
  assert_equal "$(unpassed | grep -v '^WARN own user: ')" "FAIL docker: \`docker info\` cannot reach the daemon: permission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock: Get \"http://%2Fvar%2Frun%2Fdocker.sock/v1.51/info\": dial unix /var/run/docker.sock: connect: permission denied; fix: Daniel runs sudo usermod -aG docker \$USER, then logs out and in"
  daemon_refuses "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?"
  run_bin -1 team-doctor
  assert_equal "$(line_of docker)" "FAIL docker: \`docker info\` cannot reach the daemon: Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?; fix: Daniel runs sudo systemctl enable --now docker.service"
  on_macos
  tools_at macos
  run_bin -1 team-doctor
  assert_equal "$(line_of docker)" "FAIL docker: \`docker info\` cannot reach the daemon: Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?; fix: Daniel opens Docker Desktop once and accepts its license"
  # A Mac's team account has Docker Desktop too, in its own desktop session.
  in_groups team staff
  run_bin -1 team-doctor
  assert_contains "$(line_of docker)" "; fix: Daniel opens Docker Desktop once and accepts its license"
}

@test "the docker line names rootless Docker's helper to a Linux account that is no administrator, and says the daemon that answers is rootless" {
  only_checks 040-docker.sh
  tools_at arch
  in_groups team users
  local reason helper=$CODE_CHECKOUT/bin/lib/rootless-docker
  [[ $helper != "$HOME"/* ]] || helper="~${helper#"$HOME"}"
  for reason in "permission denied while trying to connect to the Docker daemon socket" \
    "Cannot connect to the Docker daemon. Is the docker daemon running?"; do
    daemon_refuses "$reason"
    run_bin -1 team-doctor
    assert_equal "$(line_of docker)" \
      "FAIL docker: \`docker info\` cannot reach the daemon: $reason; fix: $helper install"
  done
  answer "docker info --format {{.ServerVersion}} {{.SecurityOptions}}" \
    "29.10.2 [name=seccomp,profile=builtin name=rootless name=cgroupns]"
  run_bin -0 team-doctor
  assert_equal "$(line_of docker)" "PASS docker: the Docker daemon answers (server 29.10.2, rootless)"
}

@test "the docker veth line passes on a rootless daemon, whose veths are in a network of its own" {
  only_checks 045-docker-veth.sh
  tools_at arch
  veth_addr_gen_mode 0
  answer "docker info --format {{.ServerVersion}} {{.SecurityOptions}}" "29.10.2 [name=rootless]"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'docker veth')" \
    "PASS docker veth: the Docker daemon is rootless, so its veths are in a network of its own"
}

@test "the docker veth line passes while a new veth gets no IPv6 link-local address, warns with Daniel's sysctl otherwise, and is Linux's alone" {
  only_checks 045-docker-veth.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of 'docker veth')" "PASS docker veth: net.ipv6.conf.default.addr_gen_mode is 1, so a new Docker veth gets no IPv6 link-local address"
  local fix="Daniel runs echo 'net.ipv6.conf.default.addr_gen_mode = 1' | sudo tee /etc/sysctl.d/90-docker-no-ll6.conf, then sudo sysctl --system"
  local because="so each new Docker veth gets an IPv6 link-local address, and Chromium beside a container that starts or stops can fail with net::ERR_NETWORK_CHANGED"
  # The kernel's default, EUI-64 addresses, and stable privacy ones are link-local addresses too.
  local mode
  for mode in 0 2 3; do
    veth_addr_gen_mode "$mode"
    run_bin -0 team-doctor
    assert_equal "$(line_of 'docker veth')" "WARN docker veth: net.ipv6.conf.default.addr_gen_mode is $mode, $because; fix: $fix"
  done
  # An empty value, or none under an IPv6 tree, is no setting.
  veth_addr_gen_mode ''
  run_bin -0 team-doctor
  assert_equal "$(line_of 'docker veth')" "WARN docker veth: net.ipv6.conf.default.addr_gen_mode cannot be read, $because; fix: $fix"
  rm "$TEAM_CGROUP_ROOT/proc/sys/net/ipv6/conf/default/addr_gen_mode"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'docker veth')" "WARN docker veth: net.ipv6.conf.default.addr_gen_mode cannot be read, $because; fix: $fix"
  # A kernel with IPv6 off gives a veth no address at all.
  veth_addr_gen_mode none
  run_bin -0 team-doctor
  assert_equal "$(line_of 'docker veth')" "PASS docker veth: IPv6 is off (no /proc/sys/net/ipv6), so a Docker veth gets no IPv6 link-local address"
  # Nor does a kernel whose new interfaces have IPv6 turned off by sysctl, whatever their mode.
  veth_addr_gen_mode 0
  echo 1 >"$TEAM_CGROUP_ROOT/proc/sys/net/ipv6/conf/default/disable_ipv6"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'docker veth')" "PASS docker veth: net.ipv6.conf.default.disable_ipv6 is 1, so a new Docker veth gets no IPv6 address at all"
  # Turned back on, the mode is read again.
  echo 0 >"$TEAM_CGROUP_ROOT/proc/sys/net/ipv6/conf/default/disable_ipv6"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'docker veth')" "WARN docker veth: net.ipv6.conf.default.addr_gen_mode is 0, $because; fix: $fix"
  # Docker Desktop's veths are inside its VM, so macOS has no such line, whatever the file says.
  on_macos
  tools_at macos
  run_bin -0 team-doctor
  assert_equal "$(line_of 'docker veth')" ""
  # Nor has an OS the tools are not checked for.
  stub_reply uname Linux
  printf '%s\n' 'PRETTY_NAME="Ubuntu 24.04.3 LTS"' 'ID=ubuntu' >"$TEAM_OS_RELEASE"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'docker veth')" ""
}

@test "the chrome line warns without Google Chrome or Chromium that runs, with this OS's install" {
  only_checks 050-chrome.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of chrome)" "PASS chrome: $TEAM_CHROME"
  local warn="WARN chrome: neither Google Chrome nor Chromium is installed, so chrome-devtools-axi has no browser; fix: Daniel installs google-chrome from the AUR, or runs sudo pacman -S --needed chromium"
  # A TEAM_CHROME that is no executable is no browser, as team-tickets --graph finds none there.
  chmod -x "$TEAM_CHROME"
  run_bin -0 team-doctor
  assert_equal "$(line_of chrome)" "$warn"
  rm "$TEAM_CHROME"
  run_bin -0 team-doctor
  assert_equal "$(line_of chrome)" "$warn"
  # Without the seam, Arch looks for the browser's command.
  unset TEAM_CHROME
  printf '#!/bin/sh\n' >"$TOOL_STUBS/google-chrome-stable"
  chmod +x "$TOOL_STUBS/google-chrome-stable"
  run_bin -0 team-doctor
  assert_equal "$(line_of chrome)" "PASS chrome: $TOOL_STUBS/google-chrome-stable"
  on_macos
  tools_at macos
  run_bin -0 team-doctor
  [[ -e "/Applications/Google Chrome.app" ]] ||
    assert_equal "$(line_of chrome)" "WARN chrome: Google Chrome is not installed, so chrome-devtools-axi has no browser; fix: brew install --cask google-chrome"
}

@test "on macOS the power line passes on AC power and warns on battery power or an unread source, never failing; Linux has no power line" {
  only_checks 248-power.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of power)" ""
  on_macos
  tools_at macos
  # as_macos's pmset answers AC power.
  run_bin -0 team-doctor
  assert_equal "$(line_of power)" "PASS power: on AC power; keep the lid open while this Mac holds the team, since caffeinate keeps it from idle sleep only"
  assert_equal "$(stub_calls pmset)" '["-g","batt"]'
  stub_reply pmset "Now drawing from 'Battery Power'
 -InternalBattery-0 (id=4653155)	81%; discharging; 5:12 remaining present: true"
  run_bin -0 team-doctor
  assert_equal "$(line_of power)" "WARN power: on battery power: a closed lid or a flat battery sleeps this Mac and stops the team, and the lease goes stale after 60 minutes; fix: plug this Mac in, and keep its lid open while it holds the team"
  stub_reply pmset "Now drawing from 'UPS Power'"
  run_bin -0 team-doctor
  assert_equal "$(line_of power)" "WARN power: could not read the power source (pmset -g batt: Now drawing from 'UPS Power'); fix: run pmset -g batt and read its first line"
  stub_script pmset <<'EOF'
echo "pmset: no power source information" >&2
exit 1
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of power)" "WARN power: could not read the power source (pmset -g batt: pmset: no power source information); fix: run pmset -g batt and read its first line"
  rm "$STUB_FIXTURES/pmset.sh"
  stub_reply pmset '' 1
  run_bin -0 team-doctor
  assert_equal "$(line_of power)" "WARN power: could not read the power source (pmset -g batt: no output); fix: run pmset -g batt and read its first line"
  # With no pmset at all, on a machine that has none of its own to find instead.
  rm "$BATS_TEST_TMPDIR/stubs/pmset"
  if ! command -v pmset >/dev/null; then
    run_bin -0 team-doctor
    assert_equal "$(line_of power)" "WARN power: could not read the power source (pmset -g batt: no output); fix: run pmset -g batt and read its first line"
  fi
  # --help lists the line from its file's header, between the resources and the offline lines.
  run_bin -0 team-doctor --help
  assert_equal "$(grep '^  power  ' <<<"$output")" "  power         macOS only: the power source, from pmset -g batt's first line. Passes on AC"
  [[ $(grep -n '^  resources  ' <<<"$output" | cut -d: -f1) -lt $(grep -n '^  power  ' <<<"$output" | cut -d: -f1) ]]
  [[ $(grep -n '^  power  ' <<<"$output" | cut -d: -f1) -lt $(grep -n '^  offline  ' <<<"$output" | cut -d: -f1) ]]
}

@test "the 1password line warns without op or the app, never asking the vault" {
  only_checks 150-1password.sh
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of 1password)" "PASS 1password: op and the 1Password app are installed (the vault is not asked)"
  rm "$TEAM_1PASSWORD_APP"
  run_bin -0 team-doctor
  assert_equal "$(line_of 1password)" "WARN 1password: the 1Password app is not at $TEAM_1PASSWORD_APP, so team-secrets restore can only ask for each secret to be pasted; fix: install the native 1password package from the AUR (not the Snap or Flatpak), then turn on its Settings > Developer > Integrate with 1Password CLI"
  answer "op --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of 1password)" "WARN 1password: op is not installed and the 1Password app is not at $TEAM_1PASSWORD_APP, so team-secrets restore can only ask for each secret to be pasted; fix: the tool op line's fix; install the native 1password package from the AUR (not the Snap or Flatpak), then turn on its Settings > Developer > Integrate with 1Password CLI"
  on_macos
  tools_at macos
  touch "$TEAM_1PASSWORD_APP"
  run_bin -0 team-doctor
  assert_equal "$(line_of 1password)" "PASS 1password: op and the 1Password app are installed (the vault is not asked)"
  unset TEAM_1PASSWORD_APP
  run_bin -0 team-doctor
  [[ -e /Applications/1Password.app ]] ||
    assert_equal "$(line_of 1password)" "WARN 1password: the 1Password app is not at /Applications/1Password.app, so team-secrets restore can only ask for each secret to be pasted; fix: brew install --cask 1password, then turn on its Settings > Developer > Integrate with 1Password CLI"
  # op was asked its version alone, by its tool line, never the vault.
  assert_equal "$(stub_calls op)" ""
}

@test "the secret lines fail per missing, empty, open or misplaced secret with team-secrets restore; a broken manifest fails" {
  only_checks 160-secrets.sh
  tools_at arch
  rm "$HOME/.claude/channels/discord/.env"
  : >"$HOME/.claude/channels/discord/access.json"
  chmod 644 "$HOME/Documents/projects/personal/Conventioner/.env"
  rm "$HOME/Documents/projects/personal/Conventioner/back-end/.env"
  mkdir "$HOME/Documents/projects/personal/Conventioner/back-end/.env"
  # The whole doctor, since the lines but the secret ones are asserted below.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(grep -E '^.... secret' <<<"$output")" "FAIL secret discord-bot-env: missing; fix: Daniel runs team-secrets restore in their own terminal
FAIL secret discord-access-json: empty; fix: Daniel runs team-secrets restore in their own terminal
FAIL secret conventioner-env: mode 644; fix: Daniel runs team-secrets restore in their own terminal
PASS secret conventioner-front-end-env: in place
FAIL secret conventioner-back-end-env: not a file; fix: move aside what is at its target in machine/secrets.json, then Daniel runs team-secrets restore in their own terminal
PASS secret records-token: in place"
  # Nothing else fails but the discord access line, which reads the emptied access.json, and the
  # interview and assistant channel lines, which need the missing bot token.
  assert_equal "$(unpassed | grep -v '^FAIL secret ' || true)" \
    "FAIL discord access: ~/.claude/channels/discord/access.json is empty, so the plugin delivers nothing from #coordinator; fix: the secret discord-access-json line's fix
FAIL interview channel: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env, so the bot's access to the interview channel cannot be checked; fix: the secret discord-bot-env line's fix
FAIL assistant channel: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env, so the bot's access to #assistant cannot be checked; fix: the secret discord-bot-env line's fix"
  echo '[]' >"$TEAM_HOME/machine/secrets.json"
  run_bin -1 team-doctor
  assert_equal "$(grep -E '^.... secret' <<<"$output")" "FAIL secrets: machine/secrets.json: it has no secrets array; fix: fix what team-secrets names, then run team-doctor again"
  rm "$TEAM_HOME/machine/secrets.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of secrets)" "FAIL secrets: no machine/secrets.json in $TEAM_HOME; fix: fix what team-secrets names, then run team-doctor again"
}

@test "the discord access line fails unless #coordinator's group lets in only Daniel's id, naming no id but the channel's" {
  only_checks 165-discord-access.sh 167-interview-channel.sh
  local file=$HOME/.claude/channels/discord/access.json
  local fix="fix: Daniel runs /discord:access group add 1562486564871995482 --no-mention --allow <their id> in their own Claude Code session"
  local open="so any server member's message there or in a task thread reaches the coordinator"
  local seen=''
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of 'discord access')" "PASS discord access: #coordinator's group allowFrom names only Daniel's id, so only their messages there and in task threads reach the coordinator"
  seen+=$output
  access_json "[\"$DANIEL_ID\"]" '[]'
  # The whole doctor, since the assertion reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(unpassed)" "FAIL discord access: #coordinator's group allowFrom is empty, $open; $fix"
  seen+=$output
  # A group with no allowFrom at all is the plugin's empty one.
  jq 'del(.groups[].allowFrom)' "$file" >"$BATS_TEST_TMPDIR/access.json"
  cat "$BATS_TEST_TMPDIR/access.json" >"$file"
  jq -e '.groups[] | has("allowFrom") | not' "$file"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: #coordinator's group allowFrom is empty, $open; $fix"
  access_json "[\"$DANIEL_ID\"]" "[\"$DANIEL_ID\", \"$OTHER_ID\"]"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: #coordinator's group allowFrom names Daniel's id and 1 other id, so another member's messages there and in task threads reach the coordinator; $fix"
  seen+=$output
  access_json "[\"$DANIEL_ID\"]" "[\"$OTHER_ID\", \"700000000000000003\"]"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: #coordinator's group allowFrom names 2 other ids and not Daniel's, so another member's messages there and in task threads reach the coordinator; $fix"
  seen+=$output
  # Ids written as numbers are the same ids.
  access_json "[$DANIEL_ID]" "[\"$DANIEL_ID\"]"
  run_bin -0 team-doctor
  assert_contains "$(line_of 'discord access')" "PASS discord access: "
  # Daniel's id is the top-level allowFrom's: with none, it is unknown.
  access_json '[]' "[\"$DANIEL_ID\"]"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: access.json's top-level allowFrom is empty, so no id is known as Daniel's; fix: Daniel runs /discord:access allow <their id>, then /discord:access group add 1562486564871995482 --no-mention --allow <their id>, in their own Claude Code session"
  seen+=$output
  access_json "[\"$DANIEL_ID\"]" '[]'
  jq '.groups = {"1": .groups[]}' "$file" >"$BATS_TEST_TMPDIR/access.json"
  cat "$BATS_TEST_TMPDIR/access.json" >"$file"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: access.json has no group for #coordinator, so the plugin delivers nothing from it or its threads; $fix"
  # The channel is the library's: TEAM_COORDINATOR_CHANNEL names it.
  TEAM_COORDINATOR_CHANNEL=1 run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: #coordinator's group allowFrom is empty, $open; ${fix/1562486564871995482/1}"
  echo '{"allowFrom": "nobody"}' >"$file"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: ~/.claude/channels/discord/access.json is not the plugin's access file (an object whose allowFrom lists are arrays), so the line cannot tell who #coordinator lets in; fix: Daniel moves it aside and runs team-secrets restore in their own terminal"
  echo 'not json' >"$file"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: ~/.claude/channels/discord/access.json is not JSON, so the plugin moves it aside and delivers nothing from #coordinator; fix: Daniel moves it aside and runs team-secrets restore in their own terminal"
  : >"$file"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: ~/.claude/channels/discord/access.json is empty, so the plugin delivers nothing from #coordinator; fix: the secret discord-access-json line's fix"
  rm "$file"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'discord access')" "FAIL discord access: ~/.claude/channels/discord/access.json is missing, so the plugin delivers nothing from #coordinator; fix: the secret discord-access-json line's fix"
  # No line names a member's id.
  [[ $seen != *70000000000000000* ]] || { echo "the doctor printed a member's id" >&2; return 1; }
}

@test "the interview channel line fails unless the channel is set, has no access.json group and lets the bot read, open threads, post in them and attach images" {
  only_checks 167-interview-channel.sh
  local line="interview channel" give="fix: Daniel gives the bot's role"
  local make="fix: Daniel makes a text channel for interviews, with no access.json group, and a PR sets its id as the interview line of bin/lib/discord-channels"
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of "$line")" "PASS interview channel: $INTERVIEW_ID has no access.json group, so the coordinator never hears an interview, and the bot may read it, open threads, post in them and attach images"
  # Its reads, each with the token on stdin.
  assert_equal "$(stub_calls curl | jq -r '.[-1] | select(startswith("https://discord.com/")) | ltrimstr("https://discord.com/api/v10/")')" "channels/$INTERVIEW_ID
users/@me
guilds/$GUILD_ID/members/$BOT_ID
guilds/$GUILD_ID/roles"
  [[ $(stub_calls curl) != *"$FAKE_DISCORD_TOKEN"* ]]

  # The whole doctor, since the assertion reads every line.
  TEAM_INTERVIEW_CHANNEL='' TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(unpassed)" "FAIL interview channel: no interview channel is set, so no planner can interview Daniel; $make"

  jq --arg c "$INTERVIEW_ID" '.groups[$c] = {requireMention: false, allowFrom: []}' "$HOME/.claude/channels/discord/access.json" >"$BATS_TEST_TMPDIR/access.json"
  cp "$BATS_TEST_TMPDIR/access.json" "$HOME/.claude/channels/discord/access.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL interview channel: access.json has a group for the interview channel $INTERVIEW_ID, so the plugin delivers every interview to the coordinator; fix: Daniel runs /discord:access group rm $INTERVIEW_ID in their own Claude Code session"
  access_json "[\"$DANIEL_ID\"]" "[\"$DANIEL_ID\"]"

  echo "TOKEN=dummy-secret-value" >"$HOME/.claude/channels/discord/.env"
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL interview channel: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env, so the bot's access to the interview channel cannot be checked; fix: the secret discord-bot-env line's fix"
  echo "DISCORD_BOT_TOKEN=$FAKE_DISCORD_TOKEN" >"$HOME/.claude/channels/discord/.env"

  TEAM_INTERVIEW_CHANNEL=1 run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL interview channel: Discord refused the bot's read of channels/1 (curl: (22) The requested URL returned error: 404), so the bot cannot reach the interview channel 1; $give View Channel, Read Message History, Create Public Threads, Send Messages in Threads, Attach Files in the interview channel's permissions"

  jq '.type = 2' "$STUB_FIXTURES/discord/channels/$INTERVIEW_ID.json" >"$BATS_TEST_TMPDIR/channel.json"
  cp "$BATS_TEST_TMPDIR/channel.json" "$STUB_FIXTURES/discord/channels/$INTERVIEW_ID.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL interview channel: $INTERVIEW_ID is not a text channel (type 2), so no thread opens under it; $make"

  # The bot's role, then the channel's overwrites for @everyone, the bot's roles and the bot.
  interview_server "$(interview_bits 10 11 16)" '[]'
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL interview channel: the bot lacks Create Public Threads, Send Messages in Threads, Attach Files in the interview channel $INTERVIEW_ID; $give Create Public Threads, Send Messages in Threads, Attach Files in the interview channel's permissions"
  interview_server "$(interview_bits 10 15 16 35 38)" "[{\"id\": \"$GUILD_ID\", \"type\": 0, \"allow\": \"0\", \"deny\": \"$(interview_bits 10)\"}]"
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL interview channel: the bot lacks View Channel in the interview channel $INTERVIEW_ID; $give View Channel in the interview channel's permissions"
  interview_server "$(interview_bits 10 15 16 35 38)" "[{\"id\": \"$GUILD_ID\", \"type\": 0, \"allow\": \"0\", \"deny\": \"$(interview_bits 10)\"},
    {\"id\": \"$BOT_ROLE\", \"type\": 0, \"allow\": \"$(interview_bits 10)\", \"deny\": \"0\"}]"
  run_bin -0 team-doctor
  assert_contains "$(line_of "$line")" "PASS interview channel: "
  # Another role's overwrite is not the bot's; the bot's own deny comes last.
  interview_server "$(interview_bits 10 15 16)" "[{\"id\": \"$BOT_ROLE\", \"type\": 0, \"allow\": \"$(interview_bits 35 38)\", \"deny\": \"0\"},
    {\"id\": \"$BOT_ID\", \"type\": 1, \"allow\": \"0\", \"deny\": \"$(interview_bits 38)\"},
    {\"id\": \"700000000000000049\", \"type\": 0, \"allow\": \"0\", \"deny\": \"$(interview_bits 10 15 16 35 38)\"}]"
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL interview channel: the bot lacks Send Messages in Threads in the interview channel $INTERVIEW_ID; $give Send Messages in Threads in the interview channel's permissions"
  # Attach Files is bit 15, for team post --attach, as the channel's overwrites may deny it alone.
  interview_server "$(interview_bits 10 16 35 38)" '[]'
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL interview channel: the bot lacks Attach Files in the interview channel $INTERVIEW_ID; $give Attach Files in the interview channel's permissions"
  interview_server "$(interview_bits 10 15 16 35 38)" "[{\"id\": \"$BOT_ROLE\", \"type\": 0, \"allow\": \"0\", \"deny\": \"32768\"}]"
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL interview channel: the bot lacks Attach Files in the interview channel $INTERVIEW_ID; $give Attach Files in the interview channel's permissions"
  # Administrator allows everything, whatever the overwrites deny.
  interview_server "$(interview_bits 3)" "[{\"id\": \"$BOT_ID\", \"type\": 1, \"allow\": \"0\", \"deny\": \"$(interview_bits 10 15 16 35 38)\"}]"
  run_bin -0 team-doctor
  assert_contains "$(line_of "$line")" "PASS interview channel: "
  # A permission that is not a number is never read as one.
  interview_server '$(touch pwned)' '[]'
  run_bin -1 team-doctor
  assert_contains "$(line_of "$line")" "FAIL interview channel: the bot lacks View Channel, Read Message History, Create Public Threads, Send Messages in Threads, Attach Files"
  [[ ! -e pwned && ! -e $HOME/pwned ]]

  # Discord not answering warns.
  stub_script curl <<'EOF'
echo "curl: (6) Could not resolve host: discord.com" >&2
exit 6
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of "$line")" "WARN interview channel: Discord did not answer (curl: (6) Could not resolve host: discord.com), so the bot's access to the interview channel is unchecked; fix: check the network, then run team-doctor again"
}

@test "the assistant channel line fails unless #assistant is set, unheard by the coordinator, and lets the bot read, post, open threads, attach files and react" {
  only_checks 168-assistant-channel.sh
  local line="assistant channel" give="fix: Daniel gives the bot's role"
  local all="View Channel, Send Messages, Read Message History, Create Public Threads, Send Messages in Threads, Attach Files, Add Reactions"
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of "$line")" "PASS assistant channel: $ASSISTANT_ID has no group in the coordinator's access.json, so only the assistant hears #assistant, and the bot may read it, post, open threads, post in them, attach files and react there"
  # Its reads, each with the token on stdin.
  assert_equal "$(stub_calls curl | jq -r '.[-1] | select(startswith("https://discord.com/")) | ltrimstr("https://discord.com/api/v10/")')" "channels/$ASSISTANT_ID
users/@me
guilds/$GUILD_ID/members/$BOT_ID
guilds/$GUILD_ID/roles"
  [[ $(stub_calls curl) != *"$FAKE_DISCORD_TOKEN"* ]]

  TEAM_ASSISTANT_CHANNEL='' run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL assistant channel: no assistant channel is set (TEAM_ASSISTANT_CHANNEL is empty), so the assistant would hear nothing; fix: unset TEAM_ASSISTANT_CHANNEL, so the assistant line of bin/lib/discord-channels names #assistant"

  # The coordinator's group for #assistant, whatever it lets in.
  jq --arg c "$ASSISTANT_ID" '.groups[$c] = {requireMention: true, allowFrom: []}' "$HOME/.claude/channels/discord/access.json" >"$BATS_TEST_TMPDIR/access.json"
  cp "$BATS_TEST_TMPDIR/access.json" "$HOME/.claude/channels/discord/access.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL assistant channel: the coordinator would hear #assistant: access.json has a group for it ($ASSISTANT_ID); fix: Daniel runs /discord:access group rm $ASSISTANT_ID in the coordinator"
  access_json "[\"$DANIEL_ID\"]" "[\"$DANIEL_ID\"]"

  echo "TOKEN=dummy-secret-value" >"$HOME/.claude/channels/discord/.env"
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL assistant channel: no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env, so the bot's access to #assistant cannot be checked; fix: the secret discord-bot-env line's fix"
  echo "DISCORD_BOT_TOKEN=$FAKE_DISCORD_TOKEN" >"$HOME/.claude/channels/discord/.env"

  TEAM_ASSISTANT_CHANNEL=1 run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL assistant channel: Discord refused the bot's read of channels/1 (curl: (22) The requested URL returned error: 404), so the bot cannot reach #assistant 1; $give $all in #assistant's permissions"

  jq '.type = 2' "$STUB_FIXTURES/discord/channels/$ASSISTANT_ID.json" >"$BATS_TEST_TMPDIR/channel.json"
  cp "$BATS_TEST_TMPDIR/channel.json" "$STUB_FIXTURES/discord/channels/$ASSISTANT_ID.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL assistant channel: $ASSISTANT_ID is not a text channel (type 2), so no thread opens under it; fix: Daniel makes #assistant a text channel, and a PR sets its id as the assistant line of bin/lib/discord-channels"

  # Each permission the bot lacks, by the bot's own deny there, fails alone, naming it.
  local -A bits=([View Channel]=10 [Send Messages]=11 [Read Message History]=16 [Create Public Threads]=35
    [Send Messages in Threads]=38 [Attach Files]=15 [Add Reactions]=6)
  local name
  for name in "${!bits[@]}"; do
    assistant_channel "[{\"id\": \"$BOT_ID\", \"type\": 1, \"allow\": \"0\", \"deny\": \"$(interview_bits "${bits[$name]}")\"}]"
    run_bin -1 team-doctor
    assert_equal "$(line_of "$line")" "FAIL assistant channel: the bot lacks $name in #assistant $ASSISTANT_ID, so the assistant cannot answer Daniel there in full; $give $name in #assistant's permissions"
  done
  # The role's own permissions, read as the interview channel's are, and the channel's allow.
  interview_server "$(interview_bits 10 16 35 38)" '[]'
  assistant_channel '[]'
  run_bin -1 team-doctor
  assert_equal "$(line_of "$line")" "FAIL assistant channel: the bot lacks Send Messages, Attach Files, Add Reactions in #assistant $ASSISTANT_ID, so the assistant cannot answer Daniel there in full; $give Send Messages, Attach Files, Add Reactions in #assistant's permissions"
  assistant_channel "[{\"id\": \"$BOT_ROLE\", \"type\": 0, \"allow\": \"$(interview_bits 6 11 15)\", \"deny\": \"0\"}]"
  run_bin -0 team-doctor
  assert_contains "$(line_of "$line")" "PASS assistant channel: "

  # Discord not answering warns.
  stub_script curl <<'EOF'
echo "curl: (6) Could not resolve host: discord.com" >&2
exit 6
EOF
  run_bin -0 team-doctor
  assert_equal "$(line_of "$line")" "WARN assistant channel: Discord did not answer (curl: (6) Could not resolve host: discord.com), so the bot's access to #assistant is unchecked; fix: check the network, then run team-doctor again"
}

@test "the gate-agent line fails a config.yaml that runs the gate on another agent than the code names, whatever else is set up right" {
  only_checks 170-gate-agent.sh
  tools_at arch
  local config=$HOME/.no-mistakes/config.yaml file=$CODE_CHECKOUT/bin/lib/gate-models.json
  local claude_args="agent_args_override: {claude: [--setting-sources, \"project,local\", --strict-mcp-config, --settings, $CODE_CHECKOUT/bin/lib/gate-claude-settings.json]}"
  local models="agent_config: {claude: {model: claude-haiku-5-5}} and review_agents: {reviewer: {agent: claude, model: claude-opus-5-6}, fixer: {agent: claude, model: claude-opus-5-6}}"
  local fix="fix: Daniel sets agent: claude in ~/.no-mistakes/config.yaml, with $claude_args, $models"
  # The machine's config.yaml runs the gate on opencode, complete: the wrapper installed and named,
  # opencode installed, the probe passing. The code, as shipped, names claude.
  grep -qx 'agent: opencode' "$config"
  gate_runs_on
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is opencode, but the gate runs on claude ($file); $fix"
  # So do a list of agents, auto and no agent at all.
  printf '%s\n' 'agent: [claude, opencode]' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is [claude, opencode], but the gate runs on claude ($file); $fix"
  printf '%s\n' 'agent: auto # first found' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is auto, but the gate runs on claude ($file); $fix"
  printf '%s\n' 'review:' '  agent: claude' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml names no agent, so the gate runs on whichever agent no-mistakes finds first, not on claude ($file); $fix"
  # A Claude gate needs no opencode wrapper, so a missing config.yaml is the first thing said, and
  # Daniel's step alone.
  rm "$config"
  mv "$HOME/.no-mistakes/bin/opencode-gate" "$BATS_TEST_TMPDIR/opencode-gate"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml is not there; fix: Daniel runs team-secrets restore in their own terminal (the secret no-mistakes-config)"
  # And a claude config fails where the code names opencode.
  gate_runs_on opencode
  mv "$BATS_TEST_TMPDIR/opencode-gate" "$HOME/.no-mistakes/bin/opencode-gate"
  printf '%s\n' 'agent: claude' "$claude_args" 'agent_path_override:' "  opencode: $HOME/.no-mistakes/bin/opencode-gate" >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is claude, but the gate runs on opencode ($file); fix: Daniel sets agent: opencode in ~/.no-mistakes/config.yaml (then $CODE_CHECKOUT/bin/team-bootstrap --stage tools names the wrapper in it)"
  # A file that names neither agent the doctor checks, or is not read, is the code's to fix, a
  # step the tools stage does not take for the wrapper's install.
  local unread="and team-doctor checks a claude gate or an opencode one; fix: Daniel has the code's file fixed (never the tools stage): its \"agent\" is claude or opencode, and a model it names a string"
  gate_runs_on codex
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: $file names codex for the gate to run on, $unread"
  echo '{"steps_model": "claude-haiku-5-5"}' >"$file"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: $file names no agent for the gate to run on, $unread"
  local bad
  for bad in 'not json' '{"agent": "claude", "steps_model": 5}'; do
    echo "$bad" >"$file"
    run_bin -1 team-doctor
    assert_equal "$(line_of gate-agent)" "FAIL gate-agent: $file is not read (not there, not JSON, or a value of it that is no string), $unread"
  done
}

@test "on the gate the code names, the gate-agent line passes on its models, warns on each that differs with both names, and fails a review role on another agent" {
  only_checks 170-gate-agent.sh
  # The code checkout is ~/agent-team, as the gate's settings file names it.
  ln -s "$CODE_CHECKOUT" "$HOME/agent-team"
  tools_at arch
  rm "$HOME/.no-mistakes/bin/opencode-gate"
  # The code as shipped: claude, its steps on one model and its reviewer and fixer on another.
  gate_runs_on
  local config=$HOME/.no-mistakes/config.yaml file=$CODE_CHECKOUT/bin/lib/gate-models.json
  local steps review
  steps=$(jq -r .steps_model "$file") review=$(jq -r .review_model "$file")
  assert_equal "$(jq -r .agent "$file") $steps $review" "claude claude-haiku-5-5 claude-opus-5-6"
  local args="agent_args_override: {claude: [--setting-sources, \"project,local\", --strict-mcp-config, --settings, $CODE_CHECKOUT/bin/lib/gate-claude-settings.json]}"
  local roles="review_agents: {reviewer: {agent: claude, model: $review}, fixer: {agent: claude, model: $review}}"
  local keys="agent_config: {claude: {model: $steps}} and $roles"
  local runs="config.yaml runs the gate on claude with --setting-sources project,local, --strict-mcp-config, attribution off and command-guard on Bash"
  local found="$runs, and claude is installed, and both a login shell's PATH and the daemon's find that claude"
  local named="($file names what the gate runs on)"
  local set="Daniel sets $keys in ~/.no-mistakes/config.yaml"

  # The config sops/models.md describes, in block form and in flow form; the token is never printed.
  printf '%s\n' 'agent: claude' 'api_token: fake-token-123' "$args" 'agent_config:' '  claude:' "    model: $steps" \
    'review_agents:' '  reviewer:' '    agent: claude' "    model: $review" '  fixer:' '    agent: claude' "    model: $review" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "PASS gate-agent: $found, with every step on $steps and its reviewer and fixer on $review"
  [[ $output != *fake-token-123* ]]
  printf '%s\n' 'agent: claude' "$args" "agent_config: {claude: {model: \"$steps\", effort: high}}" "$roles" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "PASS gate-agent: $found, with every step on $steps and its reviewer and fixer on $review"

  # Another model for the steps: a warning that names both, the gate still on claude.
  printf '%s\n' 'agent: claude' 'api_token: fake-token-123' "$args" 'agent_config: {claude: {model: claude-sonnet-5-6}}' "$roles" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: $found, but agent_config.claude.model is claude-sonnet-5-6, not $steps $named; fix: $set"
  [[ $output != *fake-token-123* ]]
  # Another model for a review role.
  printf '%s\n' 'agent: claude' "$args" "agent_config: {claude: {model: $steps}}" 'review_agents:' '  reviewer:' '    agent: claude' \
    '    model: claude-sonnet-5-6' '  fixer:' '    agent: claude' "    model: $review" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: $found, but review_agents.reviewer.model is claude-sonnet-5-6, not $review $named; fix: $set"
  # A role with no model, or not set, runs on the steps' model, and a later-round role counts once
  # it is set.
  printf '%s\n' 'agent: claude' "$args" "agent_config: {claude: {model: $steps}}" \
    "review_agents: {reviewer: {agent: claude}, fixer_after_round: {agent: claude, model: claude-sonnet-5-6, after_round: 2}}" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: $found, but review_agents.reviewer names no model, so that role runs on $steps, not $review; review_agents.fixer is not set, so that role runs on $steps, not $review; review_agents.fixer_after_round.model is claude-sonnet-5-6, not $review $named; fix: $set, any later-round role (reviewer_after_round, fixer_after_round) on that model too"
  # No model at all: the old config come back with the agent alone put right.
  printf '%s\n' 'agent: claude' "$args" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: $found, but agent_config.claude.model is not set, so every step runs on claude's own default model, not $steps; review_agents.reviewer is not set, so that role runs on claude's own default model, not $review; review_agents.fixer is not set, so that role runs on claude's own default model, not $review $named; fix: $set"
  # A --model among the flags wins over both keys, as no-mistakes has it.
  printf '%s\n' 'agent: claude' "${args%]\}}, --model, $review]}" "agent_config: {claude: {model: $steps}}" "$roles" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: $found, but agent_args_override.claude's --model $review wins over agent_config.claude.model, so every step runs on $review, not $steps $named; fix: $set, and takes --model out of agent_args_override.claude"

  # A model that differs is added to another warning of the line, and never hides a failure.
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [--setting-sources, project,local, --strict-mcp-config, --settings, $CODE_CHECKOUT/bin/lib/gate-claude-settings.json]}" \
    'agent_config: {claude: {model: claude-sonnet-5-6}}' "$roles" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: ${runs/project,local/project}, but agent_args_override.claude has local right after --setting-sources project, which claude takes as an argument of its own (an unquoted project,local in a flow list is two items); and agent_config.claude.model is claude-sonnet-5-6, not $steps $named; fix: Daniel quotes the sources as one item in ~/.no-mistakes/config.yaml: $args; and $set"
  printf '%s\n' 'agent: claude' 'agent_args_override: {claude: [--setting-sources, project]}' 'agent_config: {claude: {model: claude-sonnet-5-6}}' "$roles" >"$config"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml runs the gate on claude, but its agent_args_override.claude lacks --strict-mcp-config,"
  [[ $(line_of gate-agent) != *claude-sonnet-5-6* ]]

  # A review role on another agent fails, whatever its model.
  printf '%s\n' 'agent: claude' "$args" "agent_config: {claude: {model: $steps}}" \
    "review_agents: {reviewer: {agent: codex, model: $review}, fixer: {agent: claude, model: $review}, fixer_after_round: {agent: opencode}}" >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is claude, but review_agents.reviewer.agent is codex, review_agents.fixer_after_round.agent is opencode, and the gate's reviewer and fixer run on claude too ($file); fix: Daniel puts every review_agents role on claude in ~/.no-mistakes/config.yaml: $roles"

  # Where the file names models and no --model flag is set, a form the read leaves to Daniel is
  # said to be unread: review_agents fails, its agents unchecked, and agent_config warns, its model
  # unchecked.
  local form="is in a form team-doctor does not read (a line that is no plain key, list item or comment where it reads, a key given twice, a tab in the indentation, a flow collection over several lines, or a collection or an anchor where a name should be)"
  printf '%s\n' 'agent: claude' 'api_token: fake-token-123' "$args" "agent_config: {claude: {model: $steps}}" \
    'review_agents: {reviewer: {agent: claude,' "  model: $review}, fixer: {agent: claude, model: $review}}" >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's review_agents $form, so the agent its reviewer and fixer run on is unchecked; fix: Daniel writes it once, as a block mapping of plain keys indented with spaces or a one-line flow mapping, each top-level line of the file a plain key, a comment or blank: $roles"
  [[ $output != *fake-token-123* ]]
  printf '%s\n' 'agent: claude' "$args" 'agent_config: &models' '  claude:' "    model: $steps" "$roles" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: $found, but agent_config $form, so the model its steps run on is unchecked $named; fix: $set"
}

@test "on the gate the code names, the gate-agent line says a key unread, never passing it, on a line the read cannot name, a key given twice or a tab in the indentation" {
  only_checks 170-gate-agent.sh
  ln -s "$CODE_CHECKOUT" "$HOME/agent-team"
  tools_at arch
  rm "$HOME/.no-mistakes/bin/opencode-gate"
  gate_runs_on
  local config=$HOME/.no-mistakes/config.yaml file=$CODE_CHECKOUT/bin/lib/gate-models.json
  local steps=claude-haiku-5-5 review=claude-opus-5-6
  local args="agent_args_override: {claude: [--setting-sources, \"project,local\", --strict-mcp-config, --settings, $CODE_CHECKOUT/bin/lib/gate-claude-settings.json]}"
  local roles="review_agents: {reviewer: {agent: claude, model: $review}, fixer: {agent: claude, model: $review}}"
  local found="config.yaml runs the gate on claude with --setting-sources project,local, --strict-mcp-config, attribution off and command-guard on Bash, and claude is installed, and both a login shell's PATH and the daemon's find that claude"
  local form="is in a form team-doctor does not read (a line that is no plain key, list item or comment where it reads, a key given twice, a tab in the indentation, a flow collection over several lines, or a collection or an anchor where a name should be)"
  local plain="each top-level line of the file a plain key, a comment or blank"
  local unread_roles="FAIL gate-agent: ~/.no-mistakes/config.yaml's review_agents $form, so the agent its reviewer and fixer run on is unchecked; fix: Daniel writes it once, as a block mapping of plain keys indented with spaces or a one-line flow mapping, $plain: $roles"
  local unread_steps="WARN gate-agent: $found, but agent_config $form, so the model its steps run on is unchecked ($file names what the gate runs on); fix: Daniel sets agent_config: {claude: {model: $steps}} and $roles in ~/.no-mistakes/config.yaml"
  local block=('review_agents:' '  reviewer:' '    agent: claude' "    model: $review" '  fixer:' '    agent: claude' "    model: $review")

  # A later-round role on another agent, written as a mapping on the line under its key, or with a
  # blank before its colon; and the reviewer written so.
  printf '%s\n' 'agent: claude' "$args" "agent_config: {claude: {model: $steps}}" "${block[@]}" \
    '  fixer_after_round:' '    {agent: codex, model: gpt-x}' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$unread_roles"
  printf '%s\n' 'agent: claude' "$args" "agent_config: {claude: {model: $steps}}" "${block[@]}" \
    '  fixer_after_round : {agent: codex, model: gpt-x}' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$unread_roles"
  printf '%s\n' 'agent: claude' "$args" "agent_config: {claude: {model: $steps}}" 'review_agents:' '  reviewer:' \
    '    {agent: codex, model: gpt-x}' '  fixer:' '    agent: claude' "    model: $review" >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$unread_roles"
  # The steps' model written so is unchecked, never said to be claude's own default.
  printf '%s\n' 'agent: claude' "$args" 'agent_config:' "  {claude: {model: $steps}}" "$roles" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$unread_steps"

  # A key given twice, as when the fix's lines are added above an old config that keeps its own.
  printf '%s\n' 'agent: claude' "$args" "agent_config: {claude: {model: $steps}}" "$roles" 'agent: opencode' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent $form, so the agent the gate runs on is unchecked; fix: Daniel writes agent: claude once in ~/.no-mistakes/config.yaml, $plain"
  printf '%s\n' 'agent: claude' "$args" "agent_config: {claude: {model: $steps}}" "$roles" 'agent_config: {opencode: {model: deepseek/x}}' >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$unread_steps"
  # A block indented with tabs.
  printf '%s\n' 'agent: claude' "$args" 'agent_config:' $'\tclaude:' $'\t\t'"model: $steps" "$roles" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$unread_steps"
}

@test "on an opencode gate whose models the code names, the gate-agent line compares them the same way" {
  only_checks 170-gate-agent.sh
  tools_at arch
  gate_runs_on opencode deepseek/steps deepseek/review
  local config=$HOME/.no-mistakes/config.yaml wrapper=$HOME/.no-mistakes/bin/opencode-gate
  local found="config.yaml runs the gate on opencode through ~/.no-mistakes/bin/opencode-gate, the code's bin/lib/opencode-gate, opencode is installed, and its command-guard plugin refused a probe's denied shell call, and both a login shell's PATH and the daemon's find that opencode"
  local roles="review_agents: {reviewer: {agent: opencode, model: deepseek/review}, fixer: {agent: opencode, model: deepseek/review}}"
  printf '%s\n' 'agent: opencode' "agent_path_override: {opencode: $wrapper}" 'agent_config:' '  opencode:' '    model: deepseek/steps' "$roles" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "PASS gate-agent: $found, with every step on deepseek/steps and its reviewer and fixer on deepseek/review"
  printf '%s\n' 'agent: opencode' "agent_path_override: {opencode: $wrapper}" 'agent_config:' '  opencode:' '    model: deepseek/other' "$roles" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: $found, but agent_config.opencode.model is deepseek/other, not deepseek/steps ($CODE_CHECKOUT/bin/lib/gate-models.json names what the gate runs on); fix: Daniel sets agent_config: {opencode: {model: deepseek/steps}} and $roles in ~/.no-mistakes/config.yaml"
  printf '%s\n' 'agent: opencode' "agent_path_override: {opencode: $wrapper}" 'agent_config:' '  opencode:' '    model: deepseek/steps' \
    'review_agents:' '  reviewer:' '    agent: claude' '    model: claude-opus-5-6' >"$config"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is opencode, but review_agents.reviewer.agent is claude, and the gate's reviewer and fixer run on opencode too "
}

@test "on an opencode gate the gate-agent line fails while its wrapper is missing, stale or not executable, opencode is missing, or config.yaml does not run the gate on it" {
  only_checks 170-gate-agent.sh
  local wrapper=$HOME/.no-mistakes/bin/opencode-gate config=$HOME/.no-mistakes/config.yaml
  local install="mkdir -p ~/.no-mistakes/bin && install -m 755 $CODE_CHECKOUT/bin/lib/opencode-gate ~/.no-mistakes/bin/opencode-gate"
  local setting="agent_path_override: {opencode: $wrapper}" tools="$CODE_CHECKOUT/bin/team-bootstrap --stage tools"
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "PASS gate-agent: config.yaml runs the gate on opencode through ~/.no-mistakes/bin/opencode-gate, the code's bin/lib/opencode-gate, opencode is installed, and its command-guard plugin refused a probe's denied shell call, and both a login shell's PATH and the daemon's find that opencode"
  # The flow form, quoted, is read too; a comment after it is not part of the path.
  printf '%s\n' 'agent: opencode' "agent_path_override: {codex: /x/codex, opencode: \"$wrapper\"} # the gate's" >"$config"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: "

  printf '%s\n' 'agent: opencode' 'agent_path_override:' '  opencode: /usr/bin/opencode' 'log_level: info' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent_path_override does not name ~/.no-mistakes/bin/opencode-gate for opencode, so the gate's opencode reads Claude Code's config and not the gate's own; fix: $tools, which sets $setting in ~/.no-mistakes/config.yaml, that key alone"
  # A key of that name under another block is not the setting.
  printf '%s\n' 'agent: opencode' 'agent_args_override:' "  opencode: $wrapper" >"$config"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent_path_override does not name"
  # The gate's agent must be the one the code names (here opencode, as doctor_machine sets it):
  # auto, a list, another agent or none fails, with Daniel's step.
  local file=$CODE_CHECKOUT/bin/lib/gate-models.json
  local agent_fix="Daniel sets agent: opencode in ~/.no-mistakes/config.yaml (then $tools names the wrapper in it)"
  printf '%s\n' 'agent: auto # first found' 'agent_path_override:' "  opencode: $wrapper" >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is auto, but the gate runs on opencode ($file); fix: $agent_fix"
  printf '%s\n' 'agent: [claude, opencode]' 'agent_path_override:' "  opencode: $wrapper" >"$config"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is [claude, opencode], but the gate runs on opencode "
  printf '%s\n' 'agent:' '  # the first found' '  - opencode' '  - "codex" # then' 'agent_path_override:' "  opencode: $wrapper" >"$config"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is [opencode, codex], but the gate runs on opencode "
  printf '%s\n' 'agent: codex' 'agent_path_override:' "  opencode: $wrapper" >"$config"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is codex, but the gate runs on opencode "
  printf '%s\n' 'agent_path_override:' "  opencode: $wrapper" 'review:' '  agent: opencode' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml names no agent, so the gate runs on whichever agent no-mistakes finds first, not on opencode ($file); fix: $agent_fix"
  # A list of one agent is that agent.
  printf '%s\n' 'agent: ["opencode"]' 'agent_path_override:' "  opencode: $wrapper" >"$config"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
  printf '%s\n' 'agent:' '  - opencode' 'agent_path_override:' "  opencode: $wrapper" >"$config"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
  printf '%s\n' "agent: 'opencode'" 'agent_path_override:' "  opencode: $wrapper" >"$config"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
  # A comment after the key is no agent and is never printed, and the list under it is read.
  printf '%s\n' 'agent: # fake-token-123' '  - opencode' 'agent_path_override:' "  opencode: $wrapper" >"$config"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
  [[ $output != *fake-token-123* ]]
  # A name on the line under the key is unread, never said to be absent.
  printf '%s\n' 'agent:' '  opencode' 'agent_path_override:' "  opencode: $wrapper" >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent is in a form team-doctor does not read (a line that is no plain key, list item or comment where it reads, a key given twice, a tab in the indentation, a flow collection over several lines, or a collection or an anchor where a name should be), so the agent the gate runs on is unchecked; fix: Daniel writes agent: opencode once in ~/.no-mistakes/config.yaml, each top-level line of the file a plain key, a comment or blank"
  # opencode itself missing: the wrapper has nothing to run, whatever config.yaml says.
  answer "opencode --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: opencode is not installed, so the wrapper has nothing to run; fix: the tool opencode line's fix"
  assert_equal "$(line_of 'tool opencode')" "FAIL tool opencode: not installed; fix: npm uninstall -g opencode-ai && npm install -g @opencode/cli@$(lock_pin opencode)"
  # An opencode still printing OpenCode 1's bare version fails the line with the move's command.
  answer "opencode --version" "1.18.30"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'tool opencode')" "FAIL tool opencode: \`opencode --version\` printed no version; fix: npm uninstall -g opencode-ai && npm install -g @opencode/cli@$(lock_pin opencode)"
  tools_at arch
  rm "$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml is not there; fix: Daniel runs team-secrets restore in their own terminal (the secret no-mistakes-config), then $tools sets $setting in it"

  chmod 644 "$wrapper"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/bin/opencode-gate is not executable; fix: $install"
  echo 'exec opencode "$@"' >>"$wrapper"
  chmod 755 "$wrapper"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/bin/opencode-gate is not the code's bin/lib/opencode-gate; fix: $install"
  rm "$wrapper"
  # The whole doctor, since the assertion after the next reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/bin/opencode-gate is not installed; fix: $install"
  # Nothing else fails, on macOS alike.
  assert_equal "$(unpassed)" "$(line_of gate-agent)"
  on_macos
  tools_at macos
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/bin/opencode-gate is not installed; fix: $install"
}

# A fake OpenCode 1 at <dir>/opencode, as OpenCode's curl installer leaves one in ~/.opencode/bin.
curl_opencode() {
  fake_agent "$1/opencode" 1.18.30
}

@test "on an opencode gate the gate-agent line fails while a login shell's PATH finds another opencode first" {
  only_checks 170-gate-agent.sh
  tools_at arch
  local dir=$HOME/.opencode/bin shell=${SHELL##*/}
  local restart="Daniel or the coordinator runs no-mistakes daemon restart (never --force) once no gate runs"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
  local checked
  checked=$(PATH=$PATH command -v opencode)
  # OpenCode's curl installer, whose directory a login shell's rc file puts first on PATH.
  curl_opencode "$dir"
  login_path "$dir:$PATH"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: config.yaml runs the gate on opencode, but a login shell's PATH ($shell -l) finds ~/.opencode/bin/opencode (1.18.30) before the opencode the tool opencode line checked, $checked; the gate's daemon takes that PATH when it starts; fix: Daniel takes ~/.opencode/bin off PATH: removes the line of their shell's rc file that puts it there (grep -nsF '.opencode/bin' ~/.bashrc ~/.zshrc; OpenCode's own curl installer writes one under \"# opencode\") and, for OpenCode's curl install, the directory ~/.opencode/bin; then no-mistakes daemon restart (never --force) once no gate runs"
  # A login shell that finds no opencode at all.
  login_path "/usr/bin:/bin"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: config.yaml runs the gate on opencode, but a login shell's PATH ($shell -l) finds no opencode, not the opencode the tool opencode line checked, $checked; the gate's daemon takes that PATH when it starts, with the well-known directories it lacks, such as ~/.local/bin, that no-mistakes adds; fix: "
  # The login shell right, the running daemon's logged PATH still finding the shadow.
  rm "$STUB_FIXTURES/login-path"
  daemon_path "$dir:$PATH"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: config.yaml runs the gate on opencode, but the gate's daemon started with a PATH that finds ~/.opencode/bin/opencode (1.18.30) before $checked, and keeps it until it restarts; fix: $restart"
  daemon_path "/usr/bin:/bin"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "but the gate's daemon started with a PATH that finds no opencode, not $checked, and keeps it until it restarts; fix: $restart"
  # Another path to the same file, as nvm's link is, is no shadow.
  mkdir -p "$BATS_TEST_TMPDIR/link"
  ln -s "$checked" "$BATS_TEST_TMPDIR/link/opencode"
  login_path "$BATS_TEST_TMPDIR/link:$PATH"
  daemon_path "$BATS_TEST_TMPDIR/link:$PATH"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" ", and both a login shell's PATH and the daemon's find that opencode"
}

@test "the gate-agent line reads a login shell's marker through its noise, and warns while the shell or the daemon's log gives no PATH" {
  only_checks 170-gate-agent.sh
  tools_at arch
  local dir=$HOME/.opencode/bin shell=${SHELL##*/} log=$HOME/.no-mistakes/logs/daemon.log
  local restart="Daniel or the coordinator runs no-mistakes daemon restart (never --force) once no gate runs"
  local both=", and both a login shell's PATH and the daemon's find that opencode"
  curl_opencode "$dir"
  # An rc file that prints, a decoy marker among it: the last marker line is the PATH.
  echo 'Welcome back' >"$STUB_FIXTURES/login-noise"
  printf '%s\n' 'AGENT_TEAM_PATH=/decoy' >"$STUB_FIXTURES/login-decoy"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
  login_path "$dir:$PATH"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: config.yaml runs the gate on opencode, but a login shell's PATH ($shell -l) finds ~/.opencode/bin/opencode (1.18.30) before"
  rm "$STUB_FIXTURES/login-path" "$STUB_FIXTURES/login-decoy"
  # A shell that prints no marker warns, and so does one that does not end within the bound.
  touch "$STUB_FIXTURES/login-silent"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: config.yaml runs the gate on opencode, but a login shell ($shell -l) did not answer within 30 s, so whether its PATH finds another opencode first is unknown; fix: run team-doctor again; if it hangs again, Daniel checks their shell's rc file"
  rm "$STUB_FIXTURES/login-silent"
  touch "$STUB_FIXTURES/login-hang"
  TEAM_DOCTOR_LOGIN_SECONDS=1 run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "WARN gate-agent: config.yaml runs the gate on opencode, but a login shell ($shell -l) did not answer within 1 s,"
  # A daemon's shadow is still a FAIL while the login shell does not answer.
  daemon_path "$dir:$PATH"
  TEAM_DOCTOR_LOGIN_SECONDS=1 run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: config.yaml runs the gate on opencode, but the gate's daemon started with a PATH that finds ~/.opencode/bin/opencode (1.18.30)"
  rm "$STUB_FIXTURES/login-hang" "$STUB_FIXTURES/login-noise"
  # A log missing, or without the daemon's start line, warns.
  local warn="WARN gate-agent: config.yaml runs the gate on opencode, but the gate's daemon has logged no start (no \"daemon environment ready\" line in ~/.no-mistakes/logs/daemon.log), so the opencode its gate runs is unknown; fix: $restart"
  rm "$log"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$warn"
  echo 'time=2026-12-17T10:00:00.000Z level=INFO msg="daemon starting"' >"$log"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$warn"
  # The last start line is the one read, a quoted path= holding a space too.
  local spaced=$BATS_TEST_TMPDIR/a\ b checked
  checked=$(command -v opencode)
  mkdir -p "$spaced"
  ln -s "$checked" "$spaced/opencode"
  daemon_path "$spaced:$PATH"
  grep -q 'path="' "$log"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
  assert_contains "$(line_of gate-agent)" "$both"
  rm "$spaced/opencode"
  curl_opencode "$spaced"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "but the gate's daemon started with a PATH that finds ${spaced/#"$HOME"/\~}/opencode (1.18.30) before"
}

# Daniel's login shell for real: the machine's bash, run interactive, reading the sandbox's
# .bash_profile, which sets the test's PATH and then runs <lines>: real_login_shell <lines>
real_login_shell() {
  mkdir -p "$BATS_TEST_TMPDIR/real-shell"
  ln -sf "$(command -v bash)" "$BATS_TEST_TMPDIR/real-shell/bash"
  export SHELL=$BATS_TEST_TMPDIR/real-shell/bash
  printf 'export PATH=%q\n%s\n' "$PATH" "$1" >"$HOME/.bash_profile"
}

@test "on an opencode gate the gate-agent line ends a real login shell at its bound, and waits on nothing the rc file left running" {
  only_checks 170-gate-agent.sh
  tools_at arch
  local setsid late=$BATS_TEST_TMPDIR/late job=$BATS_TEST_TMPDIR/job leader=$BATS_TEST_TMPDIR/leader
  for setsid in there gone; do
    [[ $setsid == there ]] || without_command setsid
    rm -f "$leader"
    # An rc file that hangs: the shell, which ignores SIGTERM, is killed with what it started.
    real_login_shell "(sleep 3; : >'$late') &
sleep 60"
    TEAM_DOCTOR_LOGIN_SECONDS=1 run -0 timeout -k 2 25 "$CODE_CHECKOUT/bin/team-doctor"
    assert_contains "$(line_of gate-agent)" "did not answer within 1 s,"
    sleep 3
    [[ ! -e $late ]]
    # One that leaves a job holding the shell's output, and goes on: the shell has answered. The
    # shell leads a session of its own, so it has no controlling terminal.
    real_login_shell "sleep 60 &
echo \$! >'$job'
python3 -c 'import os, sys; sys.exit(os.getsid(0) != os.getppid())' && : >'$leader'"
    TEAM_DOCTOR_LOGIN_SECONDS=10 run -0 timeout -k 2 40 "$CODE_CHECKOUT/bin/team-doctor"
    assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
    [[ -e $leader ]]
    kill "$(<"$job")"
  done
}

# The grep the gate-agent FAIL's fix gives, as printed: fix_grep
fix_grep() {
  [[ $(line_of gate-agent) =~ \((grep\ [^\;\)]*) ]] && printf '%s\n' "${BASH_REMATCH[1]}"
}

@test "the grep the gate-agent fix gives finds the rc file's line, however it names the home directory" {
  only_checks 170-gate-agent.sh
  tools_at arch
  local dir=$HOME/.opencode/bin search line
  curl_opencode "$dir"
  login_path "$dir:$PATH"
  run_bin -1 team-doctor
  search=$(fix_grep)
  # OpenCode's curl installer writes the absolute directory; a hand-written line may not.
  for line in "export PATH=$dir:\$PATH" 'export PATH=$HOME/.opencode/bin:$PATH' 'export PATH=~/.opencode/bin:$PATH'; do
    printf '%s\n' '# opencode' "$line" >"$HOME/.bashrc"
    run bash -c "$search"
    assert_contains "$output" "$line"
  done
}

@test "on a Claude gate the gate-agent line fails while a login shell's PATH or the daemon's finds another claude, before it reads the flags" {
  only_checks 170-gate-agent.sh
  gate_runs_on claude
  tools_at arch
  local config=$HOME/.no-mistakes/config.yaml shell=${SHELL##*/} shadow=$BATS_TEST_TMPDIR/shadow checked
  local restart="Daniel or the coordinator runs no-mistakes daemon restart (never --force) once no gate runs"
  printf '%s\n' 'agent: claude' >"$config"
  checked=$(command -v claude)
  fake_agent "$shadow/claude" "2.0.1 (Claude Code)"
  # The flags lack, and so the line fails on them while no other claude is found.
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml runs the gate on claude, but its agent_args_override.claude lacks"
  login_path "$shadow:$PATH"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: config.yaml runs the gate on claude, but a login shell's PATH ($shell -l) finds ${shadow/#"$HOME"/\~}/claude (2.0.1 (Claude Code)) before the claude the tool claude line checked, ${checked/#"$HOME"/\~}; the gate's daemon takes that PATH when it starts; fix: Daniel takes ${shadow/#"$HOME"/\~} off PATH: removes the line of their shell's rc file that puts it there (grep -nsF '${shadow#"$HOME"/}' ~/.bashrc ~/.zshrc); then no-mistakes daemon restart (never --force) once no gate runs"
  rm "$STUB_FIXTURES/login-path"
  daemon_path "$shadow:$PATH"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: config.yaml runs the gate on claude, but the gate's daemon started with a PATH that finds ${shadow/#"$HOME"/\~}/claude (2.0.1 (Claude Code)) before ${checked/#"$HOME"/\~}, and keeps it until it restarts; fix: $restart"
  # A claude that is not installed stays the earlier FAIL.
  answer "claude --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: claude is not installed, so the gate has no agent to run; fix: the tool claude line's fix"
}

@test "on an opencode gate the gate-agent line passes only when a probe's denied shell call is refused by the command-guard plugin" {
  only_checks 170-gate-agent.sh
  tools_at arch
  local fail="FAIL gate-agent: config.yaml runs the gate on opencode through ~/.no-mistakes/bin/opencode-gate, but a probe of its command-guard plugin on a fake model failed: "
  local fix="; fix: fix what the probe names, keeping opencode at the tool opencode line's pin, then run team-doctor again"
  local guard=$CODE_CHECKOUT/bin/hooks/command-guard
  # The wrapper's opencode runs the plugin, which runs the code's command-guard on each call.
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
  assert_contains "$(line_of gate-agent)" ", and its command-guard plugin refused a probe's denied shell call"
  # An opencode that offers a tool the plugin's list has no row for: the plugin is proven and
  # refuses that tool, so the line fails naming it and its fix is a row, not a guard to mend.
  FAKE_OPENCODE_TOOLS="read later_tool" run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: config.yaml runs the gate on opencode through ~/.no-mistakes/bin/opencode-gate and its command-guard plugin refused a probe's denied shell call, but opencode offers its agents 1 tool the gate's tool list, bin/lib/opencode-guard/tools.js, has no row for: later_tool; the plugin refuses a call of each until Daniel judges it and gives it a row there; fix: judge each tool named and give it a row in bin/lib/opencode-guard/tools.js, a guarded path changed by a reviewed PR, then run team-doctor again"
  # An opencode that runs no plugin, as one that fails to load it runs none: the denied call runs.
  FAKE_OPENCODE_PLUGINS=off run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "${fail}the probe's denied shell call (rm -rf '$TMPDIR/"
  assert_contains "$(line_of gate-agent)" "/opencode-probe/denied-target') ran, so nothing refused it: opencode ran no command-guard plugin before it, or command-guard passed it, so the gate's agents may run unguarded$fix"
  # Under a scratch path holding a blank, that unrefused call removes its own target alone, never
  # what the shell would make of the path split at the blank.
  mkdir -p "$BATS_TEST_TMPDIR/a b" "$BATS_TEST_TMPDIR/a"
  echo kept >"$BATS_TEST_TMPDIR/a/kept"
  TMPDIR="$BATS_TEST_TMPDIR/a b" FAKE_OPENCODE_PLUGINS=off run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "${fail}the probe's denied shell call (rm -rf '$BATS_TEST_TMPDIR/a b/"
  assert_contains "$(line_of gate-agent)" "/opencode-probe/denied-target') ran, so nothing refused it:"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/a/kept")" kept
  # A command-guard that passes every call: the denied call runs too.
  ln -f "$(shared guard-passes-all <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
EOF
)" "$guard"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "/opencode-probe/denied-target') ran, so nothing refused it:"
  # One that refuses every call refuses the allowed one too.
  ln -f "$(shared guard-refuses-all <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
echo "Blocked by command-guard: everything" >&2
exit 2
EOF
)" "$guard"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "${fail}the probe's allowed shell call did not run (it ended error: Blocked by command-guard: everything), so the guard refuses what it should pass, so the gate's agents may run unguarded$fix"
  # One that refuses the denied call with another message: refused, but not by command-guard.
  ln -f "$(shared guard-refuses-delete <<'EOF'
#!/usr/bin/env bash
if grep -q "rm -rf"; then echo "Refused: a delete" >&2; exit 2; fi
EOF
)" "$guard"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "${fail}the probe's denied shell call ended error: Refused: a delete, not refused by command-guard, so the gate's agents may run unguarded$fix"
  # The probe itself, on an opencode that does not end within its seconds: it says so, and ends
  # it then, long before the stub's own sleep would.
  local probe=$CODE_CHECKOUT/bin/lib/opencode-probe.mjs slow start
  slow=$(shared slow-opencode <<'EOF'
#!/bin/sh
exec sleep 30
EOF
)
  start=$EPOCHREALTIME
  run -1 node "$probe" "$slow" "$CODE_CHECKOUT" "$BATS_TEST_TMPDIR/probe-slow" 2
  assert_equal "$output" "opencode did not end within 2 s"
  under_seconds 15 "$start"
  # And on one that ends leaving a process in its group behind, holding opencode's output: the
  # probe ends that process as opencode ends, so it is not held to its limit.
  local left pid
  left=$(shared left-opencode <<'EOF'
#!/bin/sh
sleep 300 &
echo $! >"$LEFT_PID_FILE"
exit 1
EOF
)
  start=$EPOCHREALTIME
  LEFT_PID_FILE=$BATS_TEST_TMPDIR/left.pid run -1 node "$probe" "$left" "$CODE_CHECKOUT" "$BATS_TEST_TMPDIR/probe-left" 20
  assert_contains "$output" "opencode never asked the probe's model for a reply (opencode exited 1"
  pid=$(cat "$BATS_TEST_TMPDIR/left.pid")
  gone_or_zombie "$pid" || { kill "$pid"; return 1; }
  under_seconds 10 "$start"
  # A zombie its parent has yet to reap counts as gone. The child ends a second in, under a parent
  # that no longer reaps it, and each wait for it is bounded.
  local parent zombie i
  bash -c 'sleep 1 & echo $! >"$1"; exec sleep 60' _ "$BATS_TEST_TMPDIR/zombie.pid" >/dev/null 2>&1 3>&- &
  parent=$!
  for ((i = 0; i < 100; i++)); do
    [[ ! -s $BATS_TEST_TMPDIR/zombie.pid ]] || break
    sleep 0.1
  done
  zombie=$(cat "$BATS_TEST_TMPDIR/zombie.pid")
  for ((i = 0; i < 100; i++)); do
    [[ $(ps -o stat= -p "$zombie" || true) != Z* ]] || break
    sleep 0.1
  done
  if [[ $(ps -o stat= -p "$zombie" || true) != Z* ]]; then
    kill "$parent" || true
    wait "$parent" || true
    echo "sleep $zombie never showed as a zombie" >&2
    return 1
  fi
  gone_or_zombie "$zombie"
  kill "$parent" || true
  wait "$parent" || true
  # An opencode that ends before it asks the model, its last line named.
  echo '[[ ${1:-} != run ]] || { echo "Error: no provider loaded" >&2; exit 1; }' >"$TOOL_ANSWERS/opencode.wrap.sh"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "${fail}opencode never asked the probe's model for a reply (opencode exited 1, its last line: Error: no provider loaded), so the gate's agents may run unguarded$fix"
  # With no node, the probe cannot run.
  answer "node --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: node is not installed, so the probe of the gate's command-guard plugin cannot run; fix: the tool node line's fix"
}

@test "on a Claude gate the gate-agent line requires --settings naming a file with commit and PR attribution off" {
  only_checks 170-gate-agent.sh
  gate_runs_on claude
  # The code checkout is ~/agent-team, as the gate's settings file names it.
  ln -s "$CODE_CHECKOUT" "$HOME/agent-team"
  tools_at arch
  rm "$HOME/.no-mistakes/bin/opencode-gate"
  local config=$HOME/.no-mistakes/config.yaml settings=$BATS_TEST_TMPDIR/gate-settings.json
  local off=$CODE_CHECKOUT/bin/lib/gate-claude-settings.json
  local sources='--setting-sources, "project,local", --strict-mcp-config'
  local fail="FAIL gate-agent: ~/.no-mistakes/config.yaml runs the gate on claude, but its agent_args_override.claude lacks --settings naming a file whose attribution.commit and attribution.pr are empty, so the gate's own commits and pull requests carry no agent line; fix: Daniel sets agent_args_override: {claude: [--setting-sources, \"project,local\", --strict-mcp-config, --settings, $off]} in ~/.no-mistakes/config.yaml"
  jq -e '.attribution.commit == "" and .attribution.pr == ""' "$off" >/dev/null

  # The code's file passes.
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [$sources, --settings, $off]}" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "PASS gate-agent: config.yaml runs the gate on claude with --setting-sources project,local, --strict-mcp-config, attribution off and command-guard on Bash, and claude is installed, and both a login shell's PATH and the daemon's find that claude"

  # With no --settings at all and nothing else lacking, it only warns, so a resume goes on until
  # Daniel adds it: team-merge still refuses a commit that carries the line.
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [$sources]}" >"$config"
  run_bin -0 team-doctor
  local fix=${fail##*; fix: }
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: config.yaml runs the gate on claude with --setting-sources project,local and --strict-mcp-config, but its agent_args_override.claude has no --settings naming a file whose attribution.commit and attribution.pr are empty, so the gate's own commits and pull request bodies may carry an agent line, which team-merge refuses, and its agents run no command-guard, so they may kill or delete what is not their own; fix: $fix"
  # With a stray item too, the warning names both.
  printf '%s\n' 'agent: claude' 'agent_args_override: {claude: [--setting-sources, project,local, --strict-mcp-config]}' >"$config"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "WARN gate-agent: config.yaml runs the gate on claude with --setting-sources project and --strict-mcp-config, but its agent_args_override.claude has no --settings naming"
  assert_contains "$(line_of gate-agent)" "so they may kill or delete what is not their own, and it has local right after --setting-sources project, which claude takes as an argument of its own"
  # --settings last, with no value.
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [$sources, --settings]}" >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$fail"
  # A file that is not there, is not JSON, or leaves attribution on or unset fails.
  local content
  for content in '' 'not json' '{}' '{"attribution": {"commit": "Co-Authored-By: Claude"}}' '{"attribution": {"sessionUrl": false}}' '{"attribution": {"commit": ""}}' '{"attribution": {"pr": ""}}'; do
    printf '%s' "$content" >"$settings"
    printf '%s\n' 'agent: claude' "agent_args_override: {claude: [$sources, --settings, $settings]}" >"$config"
    run_bin -1 team-doctor
    assert_equal "$(line_of gate-agent)" "$fail"
  done
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [$sources, --settings, $BATS_TEST_TMPDIR/no-such.json]}" >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$fail"
  # One of two with attribution on is enough, and the = form counts.
  printf '%s' '{}' >"$settings"
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [$sources, --settings, $off, \"--settings=$settings\"]}" >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$fail"
  # Any file with attribution off passes, while it runs the guard (below).
  jq '.attribution = {commit: "", pr: ""}' "$off" >"$settings"
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [$sources, \"--settings=$settings\"]}" >"$config"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent:"

  # An opencode gate never reads it.
  gate_runs_on opencode
  printf '%s\n' 'agent: opencode' "agent_path_override: {opencode: $HOME/.no-mistakes/bin/opencode-gate}" >"$config"
  install -m 755 "$CODE_CHECKOUT/bin/lib/opencode-gate" "$HOME/.no-mistakes/bin/opencode-gate"
  run_bin -0 team-doctor
  assert_contains "$(line_of gate-agent)" "PASS gate-agent: config.yaml runs the gate on opencode"
}

@test "on a Claude gate the gate-agent line warns while a --settings file runs no command-guard on Bash from this checkout" {
  only_checks 170-gate-agent.sh
  gate_runs_on claude
  tools_at arch
  rm "$HOME/.no-mistakes/bin/opencode-gate"
  local config=$HOME/.no-mistakes/config.yaml settings=$BATS_TEST_TMPDIR/gate-settings.json other=$BATS_TEST_TMPDIR/other
  local off=$CODE_CHECKOUT/bin/lib/gate-claude-settings.json
  local sources='--setting-sources, "project,local", --strict-mcp-config'
  local args="agent_args_override: {claude: [$sources, --settings, $off]}"
  local pass="PASS gate-agent: config.yaml runs the gate on claude with --setting-sources project,local, --strict-mcp-config, attribution off and command-guard on Bash, and claude is installed, and both a login shell's PATH and the daemon's find that claude"
  local fix="fix: Daniel's config names $off, and the code checkout is ~/agent-team"
  # unguarded <file>: the warning for a --settings file that runs no command-guard of this
  # checkout's
  unguarded() {
    printf '%s' "WARN gate-agent: config.yaml runs the gate on claude, but its --settings file $1 runs no command-guard on Bash, so the gate's agents may kill or delete what is not their own; $fix"
  }
  # gate_settings <PreToolUse JSON>: a settings file with attribution off and those hooks
  gate_settings() {
    jq -n --argjson pre "$1" '{attribution: {commit: "", pr: ""}, hooks: {PreToolUse: $pre}}' >"$settings"
  }
  # The code's file names the guard by $HOME, which the hook's shell expands: with the code
  # checkout at ~/agent-team it is this checkout's, and passes.
  jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | select(.command == "\"$HOME/agent-team/bin/hooks/command-guard\"" and .onFailure == "block" and .timeout == 60)' "$off" >/dev/null
  printf '%s\n' 'agent: claude' "$args" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$(unguarded "$off")"
  ln -s "$CODE_CHECKOUT" "$HOME/agent-team"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$pass"

  # A file that runs no command-guard at all, or not on Bash, warns; the gate still runs.
  local pre
  for pre in '[]' '[{"matcher": "Edit", "hooks": [{"type": "command", "command": "\"$HOME/agent-team/bin/hooks/command-guard\""}]}]' \
    '[{"matcher": "Bash", "hooks": [{"type": "command", "command": "\"$HOME/agent-team/bin/team\"", "args": ["guard", "fence"]}]}]' \
    '[{"matcher": "Bash", "hooks": [{"type": "http", "url": "http://127.0.0.1/$HOME/agent-team/bin/hooks/command-guard"}]}]' \
    '[{"matcher": "Bash", "hooks": [{"type": "command", "command": "'"'"'$HOME/agent-team/bin/hooks/command-guard'"'"'"}]}]'; do
    gate_settings "$pre"
    printf '%s\n' 'agent: claude' "agent_args_override: {claude: [$sources, --settings, $settings]}" >"$config"
    run_bin -0 team-doctor
    assert_equal "$(line_of gate-agent)" "$(unguarded "$settings")"
  done
  printf '%s' '{"attribution": {"commit": "", "pr": ""}}' >"$settings"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$(unguarded "$settings")"
  # One that names a command-guard of another checkout warns the same.
  mkdir -p "$other/bin/hooks"
  cp "$CODE_CHECKOUT/bin/hooks/command-guard" "$other/bin/hooks/command-guard"
  gate_settings "[{\"matcher\": \"Bash\", \"hooks\": [{\"type\": \"command\", \"command\": \"$other/bin/hooks/command-guard\"}]}]"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$(unguarded "$settings")"
  # This checkout's, by its own path, by ${HOME} or ~, after other hooks, on a matcher that takes
  # Bash among others or every tool, passes.
  for pre in "[{\"matcher\": \"Bash\", \"hooks\": [{\"type\": \"command\", \"command\": \"$CODE_CHECKOUT/bin/hooks/command-guard\"}]}]" \
    '[{"matcher": "Bash", "hooks": [{"type": "command", "command": "${HOME}/agent-team/bin/hooks/command-guard --x"}]}]' \
    '[{"matcher": "Bash", "hooks": [{"type": "command", "command": "~/agent-team/bin/hooks/command-guard"}]}]' \
    '[{"matcher": "Edit", "hooks": []}, {"matcher": "Edit|Bash", "hooks": [{"type": "command", "command": "true"}, {"type": "command", "command": "$HOME/agent-team/bin/hooks/command-guard"}]}]' \
    '[{"matcher": "*", "hooks": [{"type": "command", "command": "\"$HOME/agent-team/bin/hooks/command-guard\""}]}]' \
    '[{"hooks": [{"type": "command", "command": "\"$HOME/agent-team/bin/hooks/command-guard\""}]}]'; do
    gate_settings "$pre"
    run_bin -0 team-doctor
    assert_contains "$(line_of gate-agent)" "PASS gate-agent: "
  done
  # Of two files, one with no guard is enough to warn, and is the one named.
  printf '%s' '{"attribution": {"commit": "", "pr": ""}}' >"$settings"
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [$sources, --settings, $off, \"--settings=$settings\"]}" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$(unguarded "$settings")"
  # With a stray item too, the warning names both, and both fixes.
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [--setting-sources, project,local, --strict-mcp-config, --settings, $settings]}" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: config.yaml runs the gate on claude, but its --settings file $settings runs no command-guard on Bash, so the gate's agents may kill or delete what is not their own, and agent_args_override.claude has local right after --setting-sources project, which claude takes as an argument of its own (an unquoted project,local in a flow list is two items); $fix; and Daniel quotes the sources as one item in ~/.no-mistakes/config.yaml: $args"
}

@test "on a Claude gate the gate-agent line passes only while claude is installed and its flags keep it off Daniel's user settings and MCP servers" {
  only_checks 170-gate-agent.sh
  gate_runs_on claude
  # The code checkout is ~/agent-team, as the gate's settings file names it.
  ln -s "$CODE_CHECKOUT" "$HOME/agent-team"
  local config=$HOME/.no-mistakes/config.yaml
  local off=$CODE_CHECKOUT/bin/lib/gate-claude-settings.json
  local args="agent_args_override: {claude: [--setting-sources, \"project,local\", --strict-mcp-config, --settings, $off]}"
  local pass="PASS gate-agent: config.yaml runs the gate on claude with --setting-sources project,local, --strict-mcp-config, attribution off and command-guard on Bash, and claude is installed, and both a login shell's PATH and the daemon's find that claude"
  local user_lack="--setting-sources with sources that leave out user, so the gate's claude loads Daniel's user settings (their hooks, the Discord plugin, Remote Control)"
  local strict_lack="--strict-mcp-config, so the gate's claude loads Daniel's MCP servers"
  local settings_lack="--settings naming a file whose attribution.commit and attribution.pr are empty, so the gate's own commits and pull requests carry no agent line"
  local lacks="FAIL gate-agent: ~/.no-mistakes/config.yaml runs the gate on claude, but its agent_args_override.claude lacks"
  local fix="fix: Daniel sets $args in ~/.no-mistakes/config.yaml"
  tools_at arch
  # Claude's setup needs no wrapper and no agent_path_override; the token is never printed.
  rm "$HOME/.no-mistakes/bin/opencode-gate"
  printf '%s\n' 'agent: claude' 'api_token: fake-token-123' 'agent_config:' '  claude:' '    model: claude-haiku-5-5' \
    'agent_args_override:' '  claude:' '    - --setting-sources' '    - project,local' '    - --strict-mcp-config' '    - --settings' "    - $off" >"$config"
  # The whole doctor, since the token's absence is asserted of every line.
  TEAM_DOCTOR_CHECKS='' run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$pass"
  [[ $output != *fake-token-123* ]]
  # The flow form, and the = form, quoted.
  printf '%s\n' "agent: 'claude'  # the trial" "$args" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "$pass"
  printf '%s\n' 'agent: claude' 'agent_args_override:' "  claude: [--strict-mcp-config, \"--setting-sources=project\", \"--settings=$off\"]" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "PASS gate-agent: config.yaml runs the gate on claude with --setting-sources project, --strict-mcp-config, attribution off and command-guard on Bash, and claude is installed, and both a login shell's PATH and the daemon's find that claude"
  # Unquoted in a flow sequence, project,local is two items: claude gets project alone, and local
  # as an argument of its own, which warns.
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [--setting-sources, project,local, --strict-mcp-config, --settings, $off]}" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: config.yaml runs the gate on claude with --setting-sources project, --strict-mcp-config, attribution off and command-guard on Bash, but agent_args_override.claude has local right after --setting-sources project, which claude takes as an argument of its own (an unquoted project,local in a flow list is two items); fix: Daniel quotes the sources as one item in ~/.no-mistakes/config.yaml: $args"
  printf '%s\n' 'agent: claude' "agent_args_override: {claude: [--setting-sources=project,local, --strict-mcp-config, --settings, $off]}" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "WARN gate-agent: config.yaml runs the gate on claude with --setting-sources project, --strict-mcp-config, attribution off and command-guard on Bash, but agent_args_override.claude has local right after --setting-sources=project, which claude takes as an argument of its own (an unquoted project,local in a flow list is two items); fix: Daniel quotes the sources as one item in ~/.no-mistakes/config.yaml: $args"
  # A comment inside a flow mapping leaves it open on its line: a form left to Daniel.
  printf '%s\n' 'agent: claude' 'agent_args_override: {claude: [--strict-mcp-config # , --setting-sources, project]}' '  ]}' >"$config"
  run_bin -1 team-doctor
  assert_contains "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent_args_override is in a form team-doctor does not read"
  # A flag after the sources is no stray argument.
  printf '%s\n' 'agent: claude' 'agent_args_override:' "  claude: [--setting-sources, project, --model, sonnet, --strict-mcp-config, --settings, $off]" >"$config"
  run_bin -0 team-doctor
  assert_equal "$(line_of gate-agent)" "PASS gate-agent: config.yaml runs the gate on claude with --setting-sources project, --strict-mcp-config, attribution off and command-guard on Bash, and claude is installed, and both a login shell's PATH and the daemon's find that claude"
  # A claude key at the top level, not agent_args_override's child, gives claude no flags; nor
  # does one in a comment or nested in another agent's list.
  local both="$lacks --setting-sources with sources that leave out user, so the gate's claude loads Daniel's user settings (their hooks, the Discord plugin, Remote Control); --strict-mcp-config, so the gate's claude loads Daniel's MCP servers; $settings_lack; $fix"
  printf '%s\n' 'agent: claude' 'agent_args_override:' 'claude: [--setting-sources, project, --strict-mcp-config]' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$both"
  printf '%s\n' 'agent: claude' 'agent_args_override: {codex: [-c]} # , claude: [--setting-sources, project, --strict-mcp-config]' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$both"
  printf '%s\n' 'agent: claude' 'agent_args_override: {codex: [-c, claude: [--setting-sources, project, --strict-mcp-config]]}' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$both"

  # Either flag missing fails, naming what it lets in.
  printf '%s\n' 'agent: claude' 'agent_args_override:' '  claude:' '    - --setting-sources' '    - project,local' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$lacks $strict_lack; $settings_lack; $fix"
  printf '%s\n' 'agent: claude' 'agent_args_override:' '  claude: [--strict-mcp-config]' '  codex: [--setting-sources, project]' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$lacks $user_lack; $settings_lack; $fix"
  # Sources that take in user, or none, are the user settings again; one such of two is enough.
  local sources
  for sources in user 'project,user' 'local, user' '' ','; do
    printf '%s\n' 'agent: claude' 'agent_args_override:' '  claude:' '    - --setting-sources' "    - \"$sources\"" \
      '    - --strict-mcp-config' >"$config"
    run_bin -1 team-doctor
    assert_equal "$(line_of gate-agent)" "$lacks $user_lack; $settings_lack; $fix"
  done
  printf '%s\n' 'agent: claude' 'agent_args_override:' '  claude: [--setting-sources, project, --setting-sources=user, --strict-mcp-config]' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$lacks $user_lack; $settings_lack; $fix"
  # --setting-sources last, with no value.
  printf '%s\n' 'agent: claude' 'agent_args_override:' '  claude: [--strict-mcp-config, --setting-sources]' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$lacks $user_lack; $settings_lack; $fix"
  # No agent_args_override, or none for claude: both.
  printf '%s\n' 'agent: claude' 'agent_path_override:' '  claude: /usr/bin/claude' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "$lacks $user_lack; $strict_lack; $settings_lack; $fix"
  # A form the read leaves to Daniel.
  printf '%s\n' 'agent: claude' 'agent_args_override:' '  claude: [--setting-sources,' '    project, --strict-mcp-config]' >"$config"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: ~/.no-mistakes/config.yaml's agent_args_override is in a form team-doctor does not read (a flow collection over several lines, a nested one, or a scalar); fix: Daniel writes its claude list as a block or a one-line flow sequence: $args"

  # claude itself missing.
  printf '%s\n' 'agent: claude' "$args" >"$config"
  answer "claude --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of gate-agent)" "FAIL gate-agent: claude is not installed, so the gate has no agent to run; fix: the tool claude line's fix"
}

@test "the gate uv line fails while the PATH the gate's daemon started with finds no uv, and warns on another uv, on no logged start and without uv" {
  only_checks 173-gate-uv.sh
  tools_at arch
  local log=$HOME/.no-mistakes/logs/daemon.log other=$BATS_TEST_TMPDIR/other checked
  local restart="Daniel or the coordinator runs no-mistakes daemon restart (never --force) once no gate runs"
  checked=$(command -v uv)
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate uv')" "PASS gate uv: the PATH the gate's daemon started with finds the uv the tool uv line checked, $checked"

  mkdir -p "$other"
  daemon_path "$other"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'gate uv')" "FAIL gate uv: the gate's daemon started with a PATH that finds no uv, so a gate step that runs it, such as Conventioner's lint with ruff, fails; fix: Daniel puts ${checked%/*} on the PATH their login shell sets, then $restart"

  fake_agent "$other/uv" "uv 0.1.0"
  daemon_path "$other:$PATH"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate uv')" "WARN gate uv: the gate's daemon started with a PATH that finds $other/uv, not the uv the tool uv line checked, $checked, so a gate step runs another one; fix: Daniel puts ${checked%/*} before $other on the PATH their login shell sets, then $restart"
  # Another path to the same file is the same uv.
  ln -sf "$checked" "$other/uv"
  run_bin -0 team-doctor
  assert_contains "$(line_of 'gate uv')" "PASS gate uv: "

  # A stopped daemon's last start says nothing of the PATH its next one takes.
  daemon_path "$BATS_TEST_TMPDIR/none"
  answer "no-mistakes daemon status" "  daemon not running"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate uv')" "WARN gate uv: no-mistakes daemon status does not say the gate's daemon runs, so the PATH its gate steps will run under is unknown; fix: $restart"
  gate_daemon_runs
  daemon_path "$other:$PATH"

  rm "$log"
  run_bin -0 team-doctor
  assert_equal "$(line_of 'gate uv')" "WARN gate uv: the gate's daemon has logged no start (no \"daemon environment ready\" line in ~/.no-mistakes/logs/daemon.log), so whether its PATH finds uv is unknown; fix: $restart"

  answer "uv --version"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'gate uv')" "WARN gate uv: unknown, since uv is not installed; fix: the tool uv line's fix"
}

@test "the servers line fails while servers/node_modules or servers/lsp/node_modules is missing or not the install of the four package files" {
  only_checks 060-servers.sh
  local fix="$CODE_CHECKOUT/servers/install"
  local pass="PASS servers: servers/node_modules and servers/lsp/node_modules are the install of servers/package-lock.json and servers/lsp/package-lock.json"
  local stale="FAIL servers: servers/node_modules and servers/lsp/node_modules are not the install of servers/package-lock.json and servers/lsp/package-lock.json, so a toolkit, chrome-devtools-axi or a language server may run another version; fix: $fix"
  local missing="so the toolkits' servers, the sessions' chrome-devtools-mcp and the lsp toolkit's language servers cannot start; fix: $fix"
  tools_at arch
  run_bin -0 team-doctor
  assert_equal "$(line_of servers)" "$pass"
  # A changed lock of either package makes the install stale.
  cp "$CODE_CHECKOUT/servers/package-lock.json" "$BATS_TEST_TMPDIR/lock"
  echo '{"lockfileVersion": 3}' >"$CODE_CHECKOUT/servers/package-lock.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of servers)" "$stale"
  cp "$BATS_TEST_TMPDIR/lock" "$CODE_CHECKOUT/servers/package-lock.json"
  run_bin -0 team-doctor
  assert_equal "$(line_of servers)" "$pass"
  echo ' ' >>"$CODE_CHECKOUT/servers/lsp/package-lock.json"
  run_bin -1 team-doctor
  assert_equal "$(line_of servers)" "$stale"
  bash "$CODE_CHECKOUT/servers/install"
  run_bin -0 team-doctor
  assert_equal "$(line_of servers)" "$pass"
  # The language servers' install missing, though the stamp matches.
  rm -r "${CODE_CHECKOUT:?}/servers/lsp/node_modules"
  run_bin -1 team-doctor
  assert_equal "$(line_of servers)" "FAIL servers: servers/lsp/node_modules is missing, $missing"
  rm -r "${CODE_CHECKOUT:?}/servers/node_modules"
  # The whole doctor, since the last assertion reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(line_of servers)" "FAIL servers: servers/node_modules and servers/lsp/node_modules are missing, $missing"
  assert_equal "$(unpassed)" "$(line_of servers)"
  mkdir "$CODE_CHECKOUT/servers/lsp/node_modules"
  run_bin -1 team-doctor
  assert_equal "$(line_of servers)" "FAIL servers: servers/node_modules is missing, $missing"
}

# The records line's fix, after the problems it names.
RECORDS_FIX="fix what it names in the team home (team-log --check and team project --check list every problem), then run team-doctor again"

@test "the records line fails on a ledger that breaks its contract, naming its first problem and the count" {
  only_checks 180-records.sh
  tools_at arch
  printf '%s\n' '{"ts": "2026-10-24T01:00:00Z", "task": "T1", "event": "launch", "role": "builder", "session": "a1", "worktree": "/w"}' \
    'not json' >>"$TEAM_HOME/ledger.jsonl"
  # The whole doctor, since "nothing else fails" reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(line_of records)" "FAIL records: $TEAM_HOME/ledger.jsonl:1: launch needs toolkits (2 of 2 lines break the ledger contract); fix: $RECORDS_FIX"
  # Nothing else fails.
  assert_equal "$(unpassed | grep -v '^FAIL records: ' || true)" ""
  rm "$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-doctor
  assert_equal "$(line_of records)" "FAIL records: no ledger at $TEAM_HOME/ledger.jsonl; fix: $RECORDS_FIX"
}

@test "the records line fails on a ledger line written outside the Rust append, after the chain began" {
  only_checks 180-records.sh
  tools_at arch
  local empty
  empty=$(printf '' | sha256sum | cut -d' ' -f1)
  printf '%s\n' "{\"ts\":\"2026-10-24T01:00:00Z\",\"task\":\"T1\",\"event\":\"conversation\",\"conversation\":\"1563\",\"v\":1,\"prev\":\"$empty\"}" \
    >"$TEAM_HOME/ledger.jsonl"
  run_bin -0 team-doctor
  assert_equal "$(line_of records)" "PASS records: the ledger meets its contract (1 line), the registry passes (2 projects) and machine/secrets.md describes every enabled secret"
  echo '{"ts":"2026-10-24T01:01:00Z","task":"T2","event":"conversation","conversation":"1564"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin -1 team-doctor
  assert_equal "$(line_of records)" "FAIL records: $TEAM_HOME/ledger.jsonl:2: carries no v after the chain began at line 1, so it was written outside the Rust append (1 of 2 lines break the ledger contract); fix: $RECORDS_FIX"
}

@test "the records line fails on a registry team project --check refuses, naming its first problem and the count" {
  tools_at arch
  sed -i 's/^base = "main"$/base = 5/' "$TEAM_HOME/projects.toml"
  run_bin -1 team-doctor
  assert_equal "$(line_of records)" "FAIL records: $TEAM_HOME/projects.toml: conventioner.base: must be a string (2 problems); fix: $RECORDS_FIX"
  # team-config diff and the projects line refuse the same registry, and reply-scan and the content
  # scan line, which read it for the real-data markers, refuse the doctor's harmless reply and the
  # markers; nothing else fails.
  assert_equal "$(unpassed | grep -v '^FAIL records: ' | cut -d: -f1 | paste -sd , || true)" \
    "FAIL guard hooks,WARN config,FAIL plugins,WARN memory,FAIL content scan markers,FAIL projects"
}

@test "the records line fails on each enabled secret machine/secrets.md has no row for; a disabled one needs none" {
  only_checks 180-records.sh
  tools_at arch
  sed -i -e '/^| `conventioner-env` |/d' -e '/^| `discord-bot-env` |/d' -e '/^| `hub-env` |/d' "$TEAM_HOME/machine/secrets.md"
  # The whole doctor, since the second assertion reads every line.
  TEAM_DOCTOR_CHECKS='' run_bin -1 team-doctor
  assert_equal "$(line_of records)" "FAIL records: machine/secrets.md has no row for discord-bot-env, conventioner-env; fix: $RECORDS_FIX"
  assert_equal "$(unpassed | grep -v '^FAIL records: ' || true)" ""
  # Every problem at once, one after another.
  echo 'not json' >>"$TEAM_HOME/ledger.jsonl"
  rm "$TEAM_HOME/machine/secrets.md"
  run_bin -1 team-doctor
  assert_equal "$(line_of records)" "FAIL records: $TEAM_HOME/ledger.jsonl:1: not JSON (1 of 1 lines break the ledger contract); no machine/secrets.md in $TEAM_HOME; fix: $RECORDS_FIX"
}

# A UI capture (team-ui) stays on the machine that took it: the team home's git ignores it, and
# team-close removes it, so one left behind by a task that is not open is reported.
@test "the heavy runs line names the heavy-run lock's holder, or says it is free" {
  only_checks 195-heavy-runs.sh
  run_bin team-doctor
  assert_equal "$(line_of 'heavy runs')" "PASS heavy runs: free (team-heavy queues full test suites and local checks)"
  mkdir -p "$HOME/.local/state/agent-team"
  exec {held}<>"$HOME/.local/state/agent-team/heavy.lock"
  echo "tests/run all in ~/agent-team (pid 1) since 2026-10-25 10:00:00 +0000" >"$HOME/.local/state/agent-team/heavy.lock"
  flock -x "$held"
  run_bin team-doctor
  exec {held}<&-
  assert_equal "$(line_of 'heavy runs')" "PASS heavy runs: held by tests/run all in ~/agent-team (pid 1) since 2026-10-25 10:00:00 +0000"
}

@test "the heavy runs line warns on Linux while the machine gives no memory pressure signal, and says nothing of it on macOS" {
  only_checks 195-heavy-runs.sh
  local warn="WARN heavy runs: no memory pressure signal on this machine (/proc/pressure/memory), so no run is held or stopped for pressure: only the slice's limits hold; fix: boot with psi=1"
  rm "$TEAM_CGROUP_ROOT/proc/pressure/memory"
  run_bin team-doctor
  assert_equal "$(line_of 'heavy runs')" "$warn"
  # A file that is there and cannot be read is no signal either.
  mkdir "$TEAM_CGROUP_ROOT/proc/pressure/memory"
  run_bin team-doctor
  assert_equal "$(line_of 'heavy runs')" "$warn"
  on_macos
  run_bin team-doctor
  assert_equal "$(line_of 'heavy runs')" "PASS heavy runs: free (team-heavy queues full test suites and local checks)"
}

captures_pass="PASS captures: the team home's git ignores tasks/*/ui/, every capture belongs to an open task, and no slot held by no open task holds .scratch/shots/"

@test "the captures line warns while the team home's git does not ignore tasks/*/ui/, or a capture is left by a task that is not open or in an archive" {
  only_checks 190-captures.sh
  tools_at arch
  mkdir -p "$TEAM_HOME/tasks/T4/ui" "$TEAM_HOME/tasks/T5/ui" "$TEAM_HOME/tasks/T6/ui"
  touch "$TEAM_HOME/tasks/T4/ui/ui-pick.md" "$TEAM_HOME/tasks/T5/ui/page.png"
  jq -cn '{ts: "2026-10-25T10:00:00Z", task: "T4", event: "opened", project: "conventioner", path: "small",
    type: "fix", title: "t", branch: "fix/T4-t", base: "dev", base_sha: "aba9d074", worktree: "/x/T4"}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "WARN captures: tasks/T5/ui/ is left behind, by a task that is not open or in an archive (team-close removes a task's captures, and archives leave them out); fix: rm -rf $TEAM_HOME/tasks/T5/ui"
  # One in an archive is left whatever its task, and the fix quotes each path.
  mkdir -p "$TEAM_HOME/tasks/T4/scratch-my site/ui"
  touch "$TEAM_HOME/tasks/T4/scratch-my site/ui/element.png"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "WARN captures: tasks/T5/ui/, tasks/T4/scratch-my site/ui/ are left behind, by a task that is not open or in an archive (team-close removes a task's captures, and archives leave them out); fix: rm -rf $TEAM_HOME/tasks/T5/ui $TEAM_HOME/tasks/T4/scratch-my\\ site/ui"
  rm -r "${TEAM_HOME:?}/tasks/T5/ui" "${TEAM_HOME:?}/tasks/T4/scratch-my site/ui"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"
  sed -i '\#^tasks/\*/ui/$#d' "$TEAM_HOME/.git/info/exclude"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "WARN captures: the team home's git does not ignore tasks/*/ui/, so a checkpoint or handoff could carry a capture off this machine; fix: add tasks/*/ui/ to the team home's .gitignore, a records commit on dev"
}

# A slot <slot> of Conventioner's pool (its folder's number) with a screenshot in .scratch/shots/,
# detached as a returned slot is; prints its path: slot_with_shots <n>
slot_with_shots() {
  local slot=$HOME/.treehouse/Conventioner-3930b8/$1/Conventioner
  git -C "${CONVENTIONER:?}" worktree add -q --detach "$slot"
  mkdir -p "$slot/.scratch/shots/builder"
  touch "$slot/.scratch/shots/builder/page.png"
  echo "$slot"
}

# An event of Conventioner's slot <slot> in T<n>'s life, as team-open and team-close log them.
slot_opened() {
  jq -cn --arg task "$1" --arg wt "$2" '{ts: "2026-10-24T10:00:00Z", task: $task, event: "opened",
    project: "conventioner", path: "feature", type: "feat", title: "Work", branch: "feat/\($task)-work",
    base: "main", base_sha: "0000000", worktree: $wt}' >>"$TEAM_HOME/ledger.jsonl"
}
slot_closed() {
  jq -cn --arg task "$1" --arg wt "$2" --arg how "$3" '{ts: "2026-10-25T10:00:00Z", task: $task, event: "closed", archive: [],
    returned: (if $how == "returned" then [$wt] else [] end), kept: (if $how == "kept" then [$wt] else [] end)}' >>"$TEAM_HOME/ledger.jsonl"
}

@test "the captures line warns about .scratch/shots/ in a slot held by no open task, with the fix" {
  only_checks 190-captures.sh
  tools_at arch
  local shown one two
  # A slot of Conventioner's a closed task left: nothing removed it before team-close did.
  one=$(slot_with_shots 1)
  slot_opened T5 "$one"
  slot_closed T5 "$one" returned
  # shellcheck disable=SC2088 # the doctor's lines name HOME as ~
  shown='~/.treehouse/Conventioner-3930b8'
  run_bin team-doctor
  assert_equal "$(line_of captures)" "WARN captures: $shown/1/Conventioner/.scratch/shots/ is left behind, in a slot held by no open task (team-close removes .scratch/shots/ from each worktree it returns); fix: rm -rf $one/.scratch/shots"

  # A slot past the registered ones counts, a slot no ledger line names too, and each is listed
  # with its path quoted.
  two=$(slot_with_shots 7)
  run_bin team-doctor
  assert_equal "$(line_of captures)" "WARN captures: $shown/1/Conventioner/.scratch/shots/, $shown/7/Conventioner/.scratch/shots/ are left behind, in slots held by no open task (team-close removes .scratch/shots/ from each worktree it returns); fix: rm -rf $one/.scratch/shots $two/.scratch/shots"

  # A git pool's slot counts as well.
  rm -r "${one:?}/.scratch/shots" "${two:?}/.scratch/shots"
  git -C "${SITE:?}" worktree add -q --detach "$HOME/projects/site-slots/1"
  mkdir -p "$HOME/projects/site-slots/1/.scratch/shots"
  touch "$HOME/projects/site-slots/1/.scratch/shots/page.png"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "WARN captures: ~/projects/site-slots/1/.scratch/shots/ is left behind, in a slot held by no open task (team-close removes .scratch/shots/ from each worktree it returns); fix: rm -rf $HOME/projects/site-slots/1/.scratch/shots"

  # So does a git pool's numbered worktree that no slot lists, made on demand.
  rm -r "${HOME:?}/projects/site-slots/1/.scratch/shots"
  git -C "${SITE:?}" worktree add -q --detach "$SITE/.claude/worktrees/4"
  mkdir -p "$SITE/.claude/worktrees/4/.scratch/shots"
  touch "$SITE/.claude/worktrees/4/.scratch/shots/page.png"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "WARN captures: ~/projects/site/.claude/worktrees/4/.scratch/shots/ is left behind, in a slot held by no open task (team-close removes .scratch/shots/ from each worktree it returns); fix: rm -rf $SITE/.claude/worktrees/4/.scratch/shots"
}

@test "the captures line says nothing of .scratch/shots/ that is empty, or in the slot of an open task" {
  only_checks 190-captures.sh
  tools_at arch
  local slot other
  slot=$(slot_with_shots 1)
  # Held by T5, under another spelling of its path, and earlier held by a closed task.
  slot_opened T4 "$slot"
  slot_closed T4 "$slot" returned
  other=$(other_spelling "$HOME/.treehouse")
  slot_opened T5 "${other}/Conventioner-3930b8/1/Conventioner"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"

  # A legacy task, one with no opened event, holds what it launched in.
  slot=$(slot_with_shots 3)
  jq -cn --arg wt "$slot" '{ts: "2026-10-24T10:00:00Z", task: "T6", event: "launch", role: "builder", session: "4f2a9c1e", worktree: $wt, toolkits: []}' >>"$TEAM_HOME/ledger.jsonl"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"

  # An empty folder holds nothing to warn about.
  slot=$HOME/.treehouse/Conventioner-3930b8/4/Conventioner
  git -C "${CONVENTIONER:?}" worktree add -q --detach "$slot"
  mkdir -p "$slot/.scratch/shots"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"

  # A linked .scratch points at what may be another slot's, which its fix must not remove.
  other=$BATS_TEST_TMPDIR/elsewhere
  mkdir -p "$other/shots"
  touch "$other/shots/page.png"
  rm -r "${slot:?}/.scratch"
  ln -s "$other" "$slot/.scratch"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"
}

@test "the captures line leaves a kept worktree's .scratch/shots/ while it is on a branch, and warns once it is returned" {
  only_checks 190-captures.sh
  tools_at arch
  local slot
  slot=$(slot_with_shots 1)
  git -C "${slot:?}" switch -q -c feat/T5-work
  slot_opened T5 "$slot"
  slot_closed T5 "$slot" kept
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"

  # Daniel returned it by hand, so no team-close will remove them.
  git -C "${slot:?}" switch -q --detach
  run_bin team-doctor
  assert_contains "$(line_of captures)" "WARN captures: ~/.treehouse/Conventioner-3930b8/1/Conventioner/.scratch/shots/ is left behind"
}

@test "the captures line leaves a slot whose .git file names another git directory, running no git in it" {
  only_checks 190-captures.sh
  tools_at arch
  local slot
  # A kept slot Daniel returned by hand: detached, so its screenshots would be left behind, while
  # the other git directory's HEAD is on a branch.
  slot=$(slot_with_shots 1)
  slot_opened T5 "$slot"
  slot_closed T5 "$slot" kept
  git -C "${slot:?}" status >/dev/null
  run_bin team-doctor
  assert_contains "$(line_of captures)" "WARN captures: ~/.treehouse/Conventioner-3930b8/1/Conventioner/.scratch/shots/ is left behind"
  redirect_worktree_git "$slot"
  git -C "${slot:?}" status >/dev/null
  [[ -e $BATS_TEST_TMPDIR/marker ]]
  rm "$BATS_TEST_TMPDIR/marker"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"
  [[ ! -e $BATS_TEST_TMPDIR/marker ]]
}

@test "the captures line leaves a slot the checkout's record still names after its folder was removed, now another clone's worktree" {
  only_checks 190-captures.sh
  tools_at arch
  local slot record other=$HOME/firstmate/projects/Conventioner
  # The checkout's slot 1 is removed by hand, leaving its record, which git prunes only later.
  slot=$HOME/.treehouse/Conventioner-3930b8/1/Conventioner
  git -C "${CONVENTIONER:?}" worktree add -q --detach "$slot"
  record=$(sed -n 's/^gitdir: //p' "$slot/.git")
  rm -r "${slot:?}"
  # Another clone sharing the pool makes its worktree at the same path, with its screenshots.
  git clone -q "$CONVENTIONER" "$other"
  git -C "${other:?}" worktree add -q --detach "$slot"
  [[ -f $record/gitdir ]]
  mkdir -p "$slot/.scratch/shots"
  touch "$slot/.scratch/shots/page.png"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"
}

@test "the captures line leaves another clone's worktree in the pool, and judges nothing without a ledger or a registry" {
  only_checks 190-captures.sh
  tools_at arch
  local slot other=$HOME/firstmate/projects/Conventioner
  # A clone sharing the pool owns slot 1, whose screenshots are that clone's.
  git clone -q "$CONVENTIONER" "$other"
  slot=$HOME/.treehouse/Conventioner-3930b8/1/Conventioner
  git -C "${other:?}" worktree add -q --detach "$slot"
  mkdir -p "$slot/.scratch/shots"
  touch "$slot/.scratch/shots/page.png"
  # A folder holding no worktree at all is the slots line's.
  mkdir -p "$HOME/.treehouse/Conventioner-3930b8/2/Conventioner/.scratch/shots"
  touch "$HOME/.treehouse/Conventioner-3930b8/2/Conventioner/.scratch/shots/page.png"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"

  # With no ledger to read, no slot is known to be free; with no registry, no slot is known.
  slot_with_shots 3 >/dev/null
  run_bin team-doctor
  assert_contains "$(line_of captures)" "/3/Conventioner/.scratch/shots/ is left behind"
  mv "$TEAM_HOME/ledger.jsonl" "$TEAM_HOME/ledger.jsonl.aside"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"
  mv "$TEAM_HOME/ledger.jsonl.aside" "$TEAM_HOME/ledger.jsonl"
  mv "$TEAM_HOME/projects.toml" "$TEAM_HOME/projects.toml.aside"
  run_bin team-doctor
  assert_equal "$(line_of captures)" "$captures_pass"
}
