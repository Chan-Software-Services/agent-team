#!/usr/bin/env bats
# tests/ci-apt-update, which CI's rust job and the comment checker's release run as root before they
# install a package from Ubuntu's archive: that apt reads only the files that name the archive, and
# not the other sources a runner's image ships. The first tests run it on a stub apt-get and show
# which files apt is told to read; the last runs the real apt-get, where there is one, against a
# source that answers 403, as Microsoft's did on a runner, and an archive of files. Nothing here
# needs root: the script's apt directories are under the test's own (CI_APT_ROOT).

load helpers/common

ROOT='' ETC=''

setup() {
  sandbox
  ROOT=$BATS_TEST_TMPDIR/runner
  ETC=$ROOT/etc/apt
  mkdir -p "$ETC/sources.list.d" "$ROOT/var/lib/apt/lists/partial" "$ROOT/var/cache/apt/archives/partial" "$ROOT/var/lib/dpkg"
  : >"$ROOT/var/lib/dpkg/status"
  export CI_APT_ROOT=$ROOT
}

# The runner image's sources: its mirror list as a deb822 file, as an Ubuntu 24.04 runner has it,
# and Microsoft's as one line.
runner_sources() {
  cat >"$ETC/sources.list.d/ubuntu.sources" <<'EOF'
Types: deb
URIs: mirror+file:/etc/apt/apt-mirrors.txt
Suites: noble noble-updates noble-backports
Components: main universe restricted multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
  echo 'deb [arch=amd64] https://packages.microsoft.com/ubuntu/24.04/prod noble main' >"$ETC/sources.list.d/microsoft-prod.list"
}

ci_apt_update() {
  run "$REPO_ROOT/tests/ci-apt-update" "$@"
}

# A stand-in apt-get that lists, when it is called, the files its options point apt at.
stub_apt() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat >"$BATS_TEST_TMPDIR/bin/apt-get" <<'EOF'
#!/usr/bin/env bash
printf 'args:' >>"$BATS_TEST_TMPDIR/apt-calls"
printf ' %s' "$@" >>"$BATS_TEST_TMPDIR/apt-calls"
echo >>"$BATS_TEST_TMPDIR/apt-calls"
for arg; do
  case $arg in
    Dir::Etc::SourceList=*) list=${arg#*=} ;;
    Dir::Etc::SourceParts=*) parts=${arg#*=} ;;
  esac
done
{
  echo "sourcelist: $(cat "$list")"
  echo "sourceparts: $(cd "$parts" && echo *)"
} >>"$BATS_TEST_TMPDIR/apt-calls"
exit "${STUB_APT_STATUS:-0}"
EOF
  chmod +x "$BATS_TEST_TMPDIR/bin/apt-get"
  export PATH=$BATS_TEST_TMPDIR/bin:$PATH
}

@test "apt reads the image's Ubuntu mirror list and not Microsoft's source, with five retries" {
  runner_sources
  stub_apt
  ci_apt_update
  assert_equal "$status" 0
  assert_contains "$output" "ci-apt-update: keeping /etc/apt/sources.list.d/ubuntu.sources"
  if [[ $output == *microsoft* ]]; then echo "kept Microsoft's source: $output" >&2; return 1; fi
  assert_equal "$(grep -c '^args:' "$BATS_TEST_TMPDIR/apt-calls")" 1
  assert_contains "$(<"$BATS_TEST_TMPDIR/apt-calls")" "args: -o Acquire::Retries=5 -o Dir::Etc::SourceList="
  assert_contains "$(<"$BATS_TEST_TMPDIR/apt-calls")" " update"
  assert_contains "$(<"$BATS_TEST_TMPDIR/apt-calls")" "sourceparts: ubuntu.sources"
}

@test "each file that names the archive is kept, the main list and a .list file among them, and a PPA is dropped" {
  mkdir -p "$ETC/sources.list.d"
  echo 'deb http://azure.archive.ubuntu.com/ubuntu noble main' >"$ETC/sources.list"
  echo 'deb http://security.ubuntu.com/ubuntu noble-security main' >"$ETC/sources.list.d/security.list"
  echo 'deb https://ppa.launchpadcontent.net/git-core/ppa/ubuntu noble main' >"$ETC/sources.list.d/git-core.list"
  echo 'deb https://packages.microsoft.com/ubuntu/24.04/prod noble main' >"$ETC/sources.list.d/microsoft-prod.list"
  stub_apt
  ci_apt_update
  assert_equal "$status" 0
  assert_contains "$(<"$BATS_TEST_TMPDIR/apt-calls")" "sourcelist: deb http://azure.archive.ubuntu.com/ubuntu noble main"
  assert_contains "$(<"$BATS_TEST_TMPDIR/apt-calls")" "sourceparts: security.list"
}

@test "with no file that names the archive it fails saying so, and apt is never run" {
  echo 'deb https://packages.microsoft.com/ubuntu/24.04/prod noble main' >"$ETC/sources.list.d/microsoft-prod.list"
  stub_apt
  ci_apt_update
  assert_equal "$status" 1
  assert_contains "$output" "names Ubuntu's archive"
  [[ ! -e $BATS_TEST_TMPDIR/apt-calls ]]
}

@test "apt's own failure on the archive is the step's" {
  runner_sources
  stub_apt
  STUB_APT_STATUS=100 ci_apt_update
  assert_equal "$status" 100
}

@test "--help prints the header, and an argument is a malformed command line" {
  run "$REPO_ROOT/tests/ci-apt-update" --help
  assert_equal "$status" 0
  assert_contains "$output" "Usage: tests/ci-apt-update"
  ci_apt_update extra
  assert_equal "$status" 2
}

# A source that answers 403 to everything on a port of its own, until the test ends: its port in
# $BATS_TEST_TMPDIR/port.
forbidden_source() {
  python3 -I - "$BATS_TEST_TMPDIR/port" <<'EOF' &
import http.server, sys

class Forbidden(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_error(403)
    def log_message(self, *args):
        pass

server = http.server.HTTPServer(("127.0.0.1", 0), Forbidden)
with open(sys.argv[1], "w") as out:
    out.write(str(server.server_port))
server.serve_forever()
EOF
  FORBIDDEN_PID=$!
  local i
  for ((i = 0; i < 100; i++)); do [[ -s $BATS_TEST_TMPDIR/port ]] && return 0; sleep 0.1; done
  echo "the source that answers 403 did not start" >&2
  return 1
}

teardown() {
  [[ -z ${FORBIDDEN_PID:-} ]] || kill "$FORBIDDEN_PID" 2>/dev/null || true
}

@test "a source that answers 403 fails a plain apt-get update, and ci-apt-update still passes" {
  command -v apt-get >/dev/null || skip "no apt-get on this machine"
  command -v python3 >/dev/null || skip "no python3 on this machine"
  # The archive, as a repository of files whose path names archive.ubuntu.com, and the source
  # that answers 403, as Microsoft's did on 2026-12-13.
  local archive=$BATS_TEST_TMPDIR/archive.ubuntu.com/ubuntu
  mkdir -p "$archive"
  : >"$archive/Packages"
  gzip -k "$archive/Packages"
  printf 'Origin: test\nLabel: test\nSuite: test\nCodename: test\nDate: Mon, 14 Dec 2026 00:00:00 UTC\n' >"$archive/Release"
  forbidden_source
  echo "deb [trusted=yes] file:$archive ./" >"$ETC/sources.list.d/ubuntu.list"
  echo "deb [trusted=yes] http://127.0.0.1:$(<"$BATS_TEST_TMPDIR/port")/ubuntu/24.04/prod noble main" >"$ETC/sources.list.d/microsoft-prod.list"
  local plain=(apt-get -o "Dir::Etc::SourceList=/dev/null" -o "Dir::Etc::SourceParts=$ETC/sources.list.d"
    -o "Dir::State=$ROOT/var/lib/apt" -o "Dir::Cache=$ROOT/var/cache/apt" -o "Dir::State::status=$ROOT/var/lib/dpkg/status")
  run "${plain[@]}" update
  assert_equal "$status" 100
  assert_contains "$output" "403"
  ci_apt_update
  assert_equal "$status" 0
  if [[ $output == *403* ]]; then echo "the 403 source was read: $output" >&2; return 1; fi
}
