#!/usr/bin/env bats
# servers/install: installs the pinned MCP servers and the lsp toolkit's language servers (servers/lsp)
# with npm ci --ignore-scripts, staged and swapped in together, and does nothing when both installs
# already match the four package files.

load helpers/common

setup() {
  sandbox
  # A copy of this checkout's servers/ and the library it sources, so the test installs there.
  co=$BATS_TEST_TMPDIR/checkout
  mkdir -p "$co/servers/lsp" "$co/bin"
  cp "$REPO_ROOT/servers/install" "$REPO_ROOT/servers/package.json" "$REPO_ROOT/servers/package-lock.json" "$co/servers/"
  cp "$REPO_ROOT/servers/lsp/package.json" "$REPO_ROOT/servers/lsp/package-lock.json" "$co/servers/lsp/"
  cp -r "$REPO_ROOT/bin/lib" "$co/bin/"
  stub_command npm
  # npm ci, as far as the script can tell: a node_modules beside the package files it was given,
  # saying where it was made, relative to the copy's servers/.
  export CO_SERVERS=$co/servers
  stub_script npm <<'EOF'
[[ -f package.json && -f package-lock.json ]] || { echo "npm stub: no package files in $PWD" >&2; exit 1; }
mkdir -p node_modules/pkg
echo "installed in ${PWD#"$CO_SERVERS/"}" >node_modules/pkg/from
EOF
}

# from <dir>: where the install in <dir> (servers or servers/lsp, of the copy) was made.
from() {
  cat "$co/$1/node_modules/pkg/from"
}

# The stamp of the four package files, in servers/install's order.
want_stamp() {
  cat "$co/servers/package.json" "$co/servers/package-lock.json" "$co/servers/lsp/package.json" \
    "$co/servers/lsp/package-lock.json" | sha256sum | cut -d' ' -f1
}

# Nothing of a staging copy or an old install is left in the copy's servers/.
assert_no_scratch() {
  assert_equal "$(cd "$co/servers" && find . -maxdepth 1 \( -name '.staging.*' -o -name '.old.*' \))" ""
}

# run_install <status> [arguments]: run the copy's servers/install with bats' `run`.
run_install() {
  guard_sandbox
  run "$1" "$co/servers/install" "${@:2}"
}

@test "installs both packages with npm ci --ignore-scripts from a staging copy, then swaps both in" {
  run_install -0
  assert_equal "$output" "servers: installed from package-lock.json and lsp/package-lock.json"
  local ci='["ci","--ignore-scripts","--no-audit","--no-fund","--loglevel=error"]'
  assert_equal "$(stub_calls npm)" "$ci"$'\n'"$ci"
  [[ $(from servers) =~ ^"installed in .staging."[^/]+$ ]]
  [[ $(from servers/lsp) =~ ^"installed in .staging."[^/]+/lsp$ ]]
  # The stamp is the four package files', in order, and the one stamp is servers/node_modules'.
  assert_equal "$(cat "$co/servers/node_modules/.installed-from")" "$(want_stamp)"
  [[ ! -e $co/servers/lsp/node_modules/.installed-from ]]
  assert_no_scratch
}

@test "does nothing on a second run, and reinstalls when a lock changes, the language servers are missing, or with --force" {
  run_install -0
  run_install -0
  assert_equal "$output" "servers: up to date"
  assert_equal "$(stub_calls npm | wc -l)" 2

  echo ' ' >>"$co/servers/package-lock.json"
  run_install -0
  assert_equal "$output" "servers: installed from package-lock.json and lsp/package-lock.json"
  assert_equal "$(stub_calls npm | wc -l)" 4
  assert_equal "$(cat "$co/servers/node_modules/.installed-from")" "$(want_stamp)"

  echo ' ' >>"$co/servers/lsp/package-lock.json"
  run_install -0
  assert_equal "$output" "servers: installed from package-lock.json and lsp/package-lock.json"
  assert_equal "$(stub_calls npm | wc -l)" 6
  assert_equal "$(cat "$co/servers/node_modules/.installed-from")" "$(want_stamp)"

  # The stamp matches, but the language servers' install is gone.
  rm -r "${co:?}/servers/lsp/node_modules"
  run_install -0
  assert_equal "$output" "servers: installed from package-lock.json and lsp/package-lock.json"
  assert_equal "$(stub_calls npm | wc -l)" 8
  [[ -d $co/servers/lsp/node_modules ]]

  run_install -0 --force
  assert_equal "$(stub_calls npm | wc -l)" 10
  assert_no_scratch
}

@test "a failed npm ci of either package leaves both previous installs in place" {
  run_install -0
  local before before_lsp stamp
  before=$(from servers) before_lsp=$(from servers/lsp)
  stamp=$(cat "$co/servers/node_modules/.installed-from")
  stub_script npm <<<'echo "npm ERR! network" >&2; exit 1'
  run_install -1 --force
  assert_contains "$output" "install: npm ci failed for servers/package-lock.json; the previous installs, if any, are unchanged"
  assert_equal "$(from servers)" "$before"
  assert_equal "$(from servers/lsp)" "$before_lsp"
  assert_no_scratch

  # The first package installs, the second fails: neither is swapped in.
  stub_script npm <<'EOF'
if [[ $PWD == */lsp ]]; then echo "npm ERR! network" >&2; exit 1; fi
mkdir -p node_modules/pkg
echo "installed again" >node_modules/pkg/from
EOF
  run_install -1 --force
  assert_contains "$output" "install: npm ci failed for servers/lsp/package-lock.json; the previous installs, if any, are unchanged"
  assert_equal "$(from servers)" "$before"
  assert_equal "$(from servers/lsp)" "$before_lsp"
  assert_equal "$(cat "$co/servers/node_modules/.installed-from")" "$stamp"
  assert_no_scratch
}

@test "refuses any argument but --force" {
  run_install -2 --yes
  assert_equal "$output" "install: usage: servers/install [--force]"
  [[ ! -e $co/servers/node_modules ]]
}
