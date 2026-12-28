use serde_json::{Map, Value, json};
use team_model::builtin_servers::{BuiltinServer, Place};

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
            place,
        } => {
            let mut args = vec![json!("mcp"), json!("--task"), json!(task)];
            args.extend([json!("--session"), json!(session)]);
            if let Some(Place { project, worktree }) = place {
                args.extend([json!("--project"), json!(project)]);
                args.extend([json!("--worktree"), json!(worktree.to_string_lossy())]);
            }
            (
                server.name(),
                json!({"command": launcher.to_string_lossy(), "args": args}),
            )
        }
    }
}
