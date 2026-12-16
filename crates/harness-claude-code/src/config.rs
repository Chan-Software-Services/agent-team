use serde_json::{Map, Value, json};
use team_model::codegraph::BuiltinServer;

#[must_use]
pub fn mcp_servers(servers: &[BuiltinServer]) -> Value {
    let mut rendered = Map::new();
    for server in servers {
        let (name, entry) = server_entry(server);
        rendered.insert(name.to_owned(), entry);
    }
    json!({ "mcpServers": rendered })
}

fn server_entry(server: &BuiltinServer) -> (&'static str, Value) {
    match server {
        BuiltinServer::Team {
            launcher,
            task,
            session,
        } => (
            server.name(),
            json!({
                "command": launcher.to_string_lossy(),
                "args": ["mcp", "--task", task, "--session", session],
            }),
        ),
        BuiltinServer::CodeGraph { program, worktree } => (
            server.name(),
            json!({
                "command": "/bin/sh",
                "args": [
                    "-c",
                    "cd -- \"$1\" && exec \"$2\" serve --mcp --path \"$1\" --no-telemetry",
                    "codegraph-serve",
                    worktree.to_string_lossy(),
                    program.to_string_lossy(),
                ],
                "env": {"CODEGRAPH_TELEMETRY": "0", "DO_NOT_TRACK": "1", "CODEGRAPH_NO_WATCHDOG": "1"},
                "timeout": 120_000,
                "alwaysLoad": true,
            }),
        ),
    }
}
