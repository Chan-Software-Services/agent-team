#!/usr/bin/env bats
# tests/ci-gitleaks, which CI's data job, bats shards and future-clock job run to install the pinned
# gitleaks: on a stub curl that writes an archive, a matching one installs, a mismatching one fails
# naming the checksum and installs nothing, a failed download fails, as does a lock that pins no
# archive, and GITHUB_PATH gets the directory. The script runs from a checkout of its own, so its
# pin is that checkout's bin/lib/tools.lock, and no pin is restated here.

load helpers/common

setup() {
  sandbox
  # The archive the stub curl "downloads": a gitleaks that is a script, and its real checksum,
  # which `pin` writes into the checkout's lock.
  mkdir "$BATS_TEST_TMPDIR/release"
  printf '#!/bin/sh\necho gitleaks stand-in\n' >"$BATS_TEST_TMPDIR/release/gitleaks"
  chmod +x "$BATS_TEST_TMPDIR/release/gitleaks"
  tar -czf "$BATS_TEST_TMPDIR/archive.tar.gz" -C "$BATS_TEST_TMPDIR/release" gitleaks
  sha=$(sha256sum "$BATS_TEST_TMPDIR/archive.tar.gz" | cut -d' ' -f1)
  checkout=$BATS_TEST_TMPDIR/checkout
  mkdir -p "$checkout/tests" "$checkout/bin/lib"
  link_shared ci-gitleaks "$REPO_ROOT/tests/ci-gitleaks" "$checkout/tests/ci-gitleaks"
  cp "$REPO_ROOT/bin/lib/tools.lock" "$checkout/bin/lib/"
  version=$(jq -r '.tools[] | select(.name == "gitleaks").download.version' "$checkout/bin/lib/tools.lock")
  # The real curl's -O: the file is named from the URL, in the current directory.
  stub_script curl <<'EOF2'
url=${*: -1}
cp "$BATS_TEST_TMPDIR/archive.tar.gz" "./${url##*/}"
EOF2
  export GITHUB_PATH=$BATS_TEST_TMPDIR/github-path
  : >"$GITHUB_PATH"
}

ci_gitleaks() {
  run --separate-stderr "$checkout/tests/ci-gitleaks" "$@"
}

# The checkout's lock pins the stub's archive: pin
pin() {
  jq --arg sha "$sha" '(.tools[] | select(.name == "gitleaks")).download.archives["linux-amd64"].sha256 = $sha' \
    "$REPO_ROOT/bin/lib/tools.lock" >"$checkout/bin/lib/tools.lock"
}

@test "an archive that matches the checksum installs gitleaks and puts its directory on GITHUB_PATH" {
  pin
  ci_gitleaks "$BATS_TEST_TMPDIR/bin-dir"
  assert_equal "$status" 0
  run -0 "$BATS_TEST_TMPDIR/bin-dir/gitleaks"
  assert_equal "$output" "gitleaks stand-in"
  assert_equal "$(<"$GITHUB_PATH")" "$BATS_TEST_TMPDIR/bin-dir"
  assert_contains "$(<"$STUB_CALLS/curl.log")" "https://github.com/gitleaks/gitleaks/releases/download/v$version/gitleaks_${version}_linux_x64.tar.gz"
  assert_contains "$(<"$STUB_CALLS/curl.log")" '"--retry","5"'
  # A stalled transfer ends, so --retry has a failure to act on.
  assert_contains "$(<"$STUB_CALLS/curl.log")" '"--speed-limit","1","--speed-time","60"'
}

@test "a relative directory is put on GITHUB_PATH as an absolute path, and with no GITHUB_PATH nothing is written" {
  cd "$BATS_TEST_TMPDIR"
  pin
  ci_gitleaks rel-bin
  assert_equal "$status" 0
  assert_equal "$(<"$GITHUB_PATH")" "$BATS_TEST_TMPDIR/rel-bin"
  unset GITHUB_PATH
  ci_gitleaks other-bin
  assert_equal "$status" 0
  [[ -x $BATS_TEST_TMPDIR/other-bin/gitleaks ]]
}

@test "an archive that does not match the pin fails naming the checksum, and installs nothing" {
  ci_gitleaks "$BATS_TEST_TMPDIR/bin-dir"
  assert_equal "$status" 1
  assert_contains "$stderr" "does not match its pinned SHA-256 checksum"
  [[ ! -e $BATS_TEST_TMPDIR/bin-dir ]]
  assert_equal "$(<"$GITHUB_PATH")" ""
}

@test "a download that fails fails the step, and installs nothing" {
  stub_script curl <<<'exit 22'
  pin
  ci_gitleaks "$BATS_TEST_TMPDIR/bin-dir"
  assert_equal "$status" 1
  assert_contains "$stderr" "the download of gitleaks_${version}_linux_x64.tar.gz failed"
  [[ ! -e $BATS_TEST_TMPDIR/bin-dir ]]
}

@test "a lock that pins no gitleaks archive fails saying so, and installs nothing" {
  jq 'del(.tools[] | select(.name == "gitleaks"))' "$REPO_ROOT/bin/lib/tools.lock" >"$checkout/bin/lib/tools.lock"
  ci_gitleaks "$BATS_TEST_TMPDIR/bin-dir"
  assert_equal "$status" 1
  assert_contains "$stderr" "pins no gitleaks archive"
  [[ ! -e $BATS_TEST_TMPDIR/bin-dir ]]
  assert_equal "$(<"$GITHUB_PATH")" ""
}

@test "--help prints the header, and no directory or two are a malformed command line" {
  run "$REPO_ROOT/tests/ci-gitleaks" --help
  assert_equal "$status" 0
  assert_contains "$output" "Usage: tests/ci-gitleaks <dir>"
  ci_gitleaks
  assert_equal "$status" 2
  ci_gitleaks a b
  assert_equal "$status" 2
}
