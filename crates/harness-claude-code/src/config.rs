use serde_json::{Map, Value, json};
use team_model::builtin_servers::BuiltinServer;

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
    }
}
