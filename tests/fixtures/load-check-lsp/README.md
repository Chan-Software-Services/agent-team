# Load check language server fixtures

Toolkits for `tests/team-load-check.bats`, which copies each into a code checkout of its own under `toolkits/`.
No server here ever starts: the load check reads their declarations only.

- `typed/`: `plugin.json`'s `lspServers` as an object, three servers: `python` (`.py`, `.pyi`), `typescript` (`.ts`, `.tsx`) and `golang` (`.go`), which the test's checkout has no file for.
- `file-form/`: a `.lsp.json` and no `plugin.json`, one server, `shell` (`.sh`).
- `path-form/`: `lspServers` as a path string to `servers.json`, one server, `restructuredtext` (`.rst`).
- `array-form/`: `lspServers` as a list of a path, `more.json` (`yaml`, `.yml`), and an object (`toml`, `.toml`).
- `empty/`: `lspServers` an empty object, so it declares no language server.
