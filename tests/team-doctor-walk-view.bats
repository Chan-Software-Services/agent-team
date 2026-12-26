#!/usr/bin/env bats
# team-doctor's walk view line: on a headless host, what walk-view check says of its Tailscale
# setup, on the machine tests/helpers/doctor.bash builds, with tailscale a stub and the tailnet's
# connections the preload tests/toolkits/helpers/fake-tailnet.cjs answers for.

load helpers/common
load helpers/doctor

setup() {
  sandbox
  doctor_machine
  tools_at arch
  only_checks 192-walk-view.sh
  mkdir -p "$CODE_CHECKOUT/toolkits/frontend"
  local part
  for part in scripts walk-view; do
    link_shared "frontend-$part" "$REPO_ROOT/toolkits/frontend/$part" "$CODE_CHECKOUT/toolkits/frontend/$part"
  done
  export FAKE_TAILNET=$STUB_FIXTURES/tailnet.json
  export NODE_OPTIONS="--require=$REPO_ROOT/tests/toolkits/helpers/fake-tailnet.cjs"
  echo '{"connects": {}}' >"$FAKE_TAILNET"
  tailnet_status '["tag:team-host"]' true
  echo '{"TCP":{"80":{"HTTP":true}},"Web":{"team-host.example.ts.net:80":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:7979"}}}}}' \
    >"$STUB_FIXTURES/serve.json"
  stub_command tailscale
  stub_script tailscale <<'EOF'
case "$*" in
  "status --json") cat "$STUB_FIXTURES/status.json" ;;
  "serve status --json") cat "$STUB_FIXTURES/serve.json" ;;
  *) echo "tailscale stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
  # No test reaches a real tailscale: the stub is the one on PATH.
  assert_equal "$(command -v tailscale)" "$BATS_TEST_TMPDIR/stubs/tailscale"
  headless multi-user.target
  line="; fix: sops/machine-setup.md, \"A headless host\", \"The walk view's network\""
}

# tailnet_status <this host's tags> <whether the laptop is online>
tailnet_status() {
  jq -n --argjson tags "$1" --argjson online "$2" '{BackendState: "Running",
    Self: {ID: "self", DNSName: "team-host.example.ts.net.", Tags: $tags},
    User: {"1": {LoginName: "someone@example.com"}},
    Peer: {k1: {ID: "n1", DNSName: "laptop.example.ts.net.", UserID: 1, TailscaleIPs: ["100.64.0.1"], Online: $online}}}' \
    >"$STUB_FIXTURES/status.json"
}

headless() {
  printf '%s\n' "$1" >"$STUB_FIXTURES/default-target"
  rm -f "$STUB_CALLS/systemctl.log"
  stub_script systemctl <<'EOF'
case "$*" in
  get-default) cat "$STUB_FIXTURES/default-target" ;;
  "show -p LoadState --value display-manager.service") echo loaded ;;
  *) echo "systemctl stub: unplanned call: $*" >&2; exit 127 ;;
esac
EOF
}

@test "the walk view line passes when the check passes, and warns of a device never tested" {
  tailnet_status '["tag:team-host"]' false
  run_bin team-doctor
  assert_equal "$(line_of 'walk view')" "WARN walk view: never tested: laptop$line"

  tailnet_status '["tag:team-host"]' true
  run_bin team-doctor
  assert_equal "$(line_of 'walk view')" "PASS walk view: Tailscale serves the walk view to your devices, and none of them answered this host when last tried"

  # Once ok, a device that is off keeps the line passing.
  tailnet_status '["tag:team-host"]' false
  run_bin team-doctor
  assert_equal "$(line_of 'walk view')" "PASS walk view: Tailscale serves the walk view to your devices, and none of them answered this host when last tried"
}

@test "the walk view line warns of a device that failed and was not tried since, and of no device" {
  echo '{"connects": {"100.64.0.1:22": "connected"}}' >"$FAKE_TAILNET"
  run_bin -1 team-doctor
  tailnet_status '["tag:team-host"]' false
  run_bin team-doctor
  assert_equal "$(line_of 'walk view')" "WARN walk view: failed when last tried and not tried since: laptop$line"

  jq '.Peer = {}' "$STUB_FIXTURES/status.json" >"$STUB_FIXTURES/status.new"
  mv "$STUB_FIXTURES/status.new" "$STUB_FIXTURES/status.json"
  run_bin team-doctor
  assert_equal "$(line_of 'walk view')" "WARN walk view: no device of yours is on the tailnet$line"
}

@test "the walk view line fails on a point the check fails, naming it" {
  tailnet_status '[]' true
  run_bin -1 team-doctor
  assert_equal "$(line_of 'walk view')" "FAIL walk view: this host has no tag, not tag:team-host alone$line"

  tailnet_status '["tag:team-host"]' true
  echo '{"connects": {"100.64.0.1:22": "connected"}}' >"$FAKE_TAILNET"
  run_bin -1 team-doctor
  assert_equal "$(line_of 'walk view')" "FAIL walk view: laptop: took a connection on port 22 (last ok never)$line"
}

@test "the walk view line passes where Tailscale is not set up, and is absent on a host with a screen" {
  rm "$BATS_TEST_TMPDIR/stubs/tailscale"
  without_command tailscale
  run -1 command -v tailscale
  run_bin team-doctor
  assert_equal "$(line_of 'walk view')" "PASS walk view: Tailscale is not set up here, so walks on this host go over SSH alone"

  headless graphical.target
  run_bin team-doctor
  run -1 line_of 'walk view'
}
