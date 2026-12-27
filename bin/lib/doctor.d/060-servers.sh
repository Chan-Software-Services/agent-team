# servers       servers/node_modules and servers/lsp/node_modules (the code checkout's) are the
#               install of servers/package.json, servers/lsp/package.json and their locks, by the
#               stamp servers/install leaves: the toolkits' MCP servers, the chrome-devtools-mcp
#               every session's chrome-devtools-axi runs and the lsp toolkit's language servers.
#               The fix is servers/install.
# shellcheck shell=bash
# shellcheck disable=SC2154 # bin, the doctor's

# The stamp servers/install writes, against the four package files it came from, in its order.
servers=$(dirname "$bin")/servers
servers_missing=()
for servers_install in servers/node_modules servers/lsp/node_modules; do
  [[ -d $(dirname "$servers")/$servers_install ]] || servers_missing+=("$servers_install")
done
if ((${#servers_missing[@]} > 0)); then
  if ((${#servers_missing[@]} == 1)); then servers_missing_text="${servers_missing[0]} is"; else servers_missing_text="${servers_missing[0]} and ${servers_missing[1]} are"; fi
  report servers FAIL "$servers_missing_text missing, so the toolkits' servers, the sessions' chrome-devtools-mcp and the lsp toolkit's language servers cannot start" "$(tilde "$servers")/install"
elif [[ $(cat "$servers/node_modules/.installed-from" 2>/dev/null) != "$(cat "$servers/package.json" "$servers/package-lock.json" "$servers/lsp/package.json" "$servers/lsp/package-lock.json" | sha256sum | cut -d' ' -f1)" ]]; then
  report servers FAIL "servers/node_modules and servers/lsp/node_modules are not the install of servers/package-lock.json and servers/lsp/package-lock.json, so a toolkit, chrome-devtools-axi or a language server may run another version" "$(tilde "$servers")/install"
else
  report servers PASS "servers/node_modules and servers/lsp/node_modules are the install of servers/package-lock.json and servers/lsp/package-lock.json"
fi
