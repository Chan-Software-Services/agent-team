# Production checks for the tests of teamd's uptime round (team uptime run): `load helpers/inbox`
# and `load helpers/uptime`, then in setup, after the sandbox:
#   discord_stub                    the stub Discord the door posts to (tests/helpers/common.bash)
#   uptime_curl                     curl answering the known-good fetch, else the machine's own curl
#   base=$(uptime_server)           the stub production, http://127.0.0.1:<port>
#   uptime_check conventioner api "$base/api" '"status":"ok"'
#   uptime_answer api 200 '{"status":"ok"}'
#
# and kill the servers in teardown with uptime_teardown.
#
# uptime_server            starts tests/helpers/http-check.py on a free port of 127.0.0.1, serving
#                          $UPTIME_DIR ($BATS_TEST_TMPDIR/uptime), its pid a line of
#                          $BATS_TEST_TMPDIR/http.pids, and prints its base URL
#
# uptime_answer <name> <status> <body>
#                          GET /<name> answers <status> with <body>, from the next request on
# uptime_hang <name>       GET /<name> answers only after 60 s
#
# uptime_requests          each request the stub served, one JSON line {path, method, headers}
# uptime_check <project> <name> <url> <expect>
#                          appends an [[<project>.uptime]] table to the sandbox's registry
# uptime_curl              installs a curl stub that answers teamd's fetch of https://github.com/
#                          with the status in $STUB_FIXTURES/known-good (200 when there is none),
#                          or as an unreachable host when it says unreachable, and runs the
#                          machine's own curl for the rest, its argv still logged as every stub's
#                          (stub_calls curl); the fetch of a check set to hang has its --max-time
#                          and --connect-timeout cut to 1 s, and every other keeps them, so a slow
#                          answer on a loaded machine is still read; while $STUB_FIXTURES/curl-held
#                          exists a check's fetch waits, 10 s at most
# uptime_known_good <status | unreachable>
#                          what the stub curl's https://github.com/ answers from the next fetch on
# uptime_posts             the text of each post teamd made in #coordinator, in order (a post of
#                          several checks is a line each)
#
# uptime_holder [<machine>]
#                          names this machine <machine> (default home-pc) and writes the lease
#                          record team lease leaves on its holder, with no origin
# uptime_status <filter>   jq -r <filter> on team uptime --json
# shellcheck shell=bash

UPTIME_DIR=$BATS_TEST_TMPDIR/uptime

uptime_server() {
  local port=$BATS_TEST_TMPDIR/uptime.port
  mkdir -p "$UPTIME_DIR"
  rm -f "$port"
  python3 -I "$REPO_ROOT/tests/helpers/http-check.py" "$UPTIME_DIR" "$port" </dev/null >/dev/null 2>"$port.err" 3>&- &
  echo $! >>"$BATS_TEST_TMPDIR/http.pids"
  for _ in $(seq 1 200); do
    [[ ! -s $port ]] || break
    pause 0.05
  done
  if [[ ! -s $port ]]; then
    echo "uptime_server: the server wrote no port in 10 s: $(cat "$port.err")" >&2
    return 1
  fi
  echo "http://127.0.0.1:$(cat "$port")"
}

uptime_answer() {
  mkdir -p "$UPTIME_DIR"
  jq -n --argjson status "$2" --arg body "$3" '{status: $status, body: $body, hang: false}' >"$UPTIME_DIR/$1.json"
}

uptime_hang() {
  mkdir -p "$UPTIME_DIR"
  jq -n '{status: 200, body: "", hang: true}' >"$UPTIME_DIR/$1.json"
}

uptime_requests() {
  cat "$UPTIME_DIR/requests.jsonl" 2>/dev/null || true
}

uptime_check() {
  printf '\n[[%s.uptime]]\nname = %s\nurl = %s\nexpect = %s\n' "$1" \
    "$(jq -n --arg v "$2" '$v')" "$(jq -n --arg v "$3" '$v')" "$(jq -n --arg v "$4" '$v')" >>"$TEAM_HOME/projects.toml"
}

uptime_teardown() {
  [[ ! -f $BATS_TEST_TMPDIR/http.pids ]] || xargs kill <"$BATS_TEST_TMPDIR/http.pids" 2>/dev/null || true
}

uptime_curl() {
  local real
  real=$(PATH=${PATH//"$BATS_TEST_TMPDIR/stubs:"/} command -v curl)
  {
    echo 'if [[ ${*: -1} == https://github.com/ ]]; then'
    echo '  known=$(cat "$STUB_FIXTURES/known-good" 2>/dev/null || echo 200)'
    echo '  if [[ $known == unreachable ]]; then'
    echo '    echo "curl: (7) Failed to connect to github.com port 443: Connection refused" >&2'
    echo '    printf 000'
    echo '    exit 7'
    echo '  fi'
    echo '  printf %s "$known"'
    echo '  exit 0'
    echo 'fi'
    echo 'for _ in $(seq 1 200); do'
    echo '  [[ -e $STUB_FIXTURES/curl-held ]] || break'
    echo '  sleep 0.05'
    echo 'done'
    echo 'url=${*: -1}'
    printf 'jq -e .hang %q/"${url##*/}.json" >/dev/null 2>&1 || exec %q "$@"\n' "$UPTIME_DIR" "$real"
    echo 'cut=() before='
    echo 'for arg in "$@"; do'
    echo '  [[ $before != --max-time && $before != --connect-timeout ]] || arg=1'
    echo '  cut+=("$arg") before=$arg'
    echo 'done'
    printf 'exec %q "${cut[@]}"\n' "$real"
  } | stub_script curl
}

uptime_known_good() {
  echo "$1" >"$STUB_FIXTURES/known-good"
}

uptime_posts() {
  door_alerts
}

uptime_holder() {
  local machine=${1:-home-pc}
  mkdir -p "$HOME/.config/agent-team" "$HOME/.local/state/agent-team"
  echo "$machine" >"$HOME/.config/agent-team/machine"
  jq -n --arg machine "$machine" '{holder: $machine, state: "held", epoch: 1, renewed_at: (now | floor | todate)}' \
    >"$HOME/.local/state/agent-team/lease.json"
}

uptime_status() {
  "$REPO_ROOT/bin/team" uptime --json | jq -r "$1"
}
