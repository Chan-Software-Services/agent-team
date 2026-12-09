use std::path::PathBuf;

use harness_claude_code::config::mcp_servers;
use serde_json::json;
use team_model::codegraph::BuiltinServer;

fn team() -> BuiltinServer {
    BuiltinServer::Team {
        launcher: PathBuf::from("/code/bin/team"),
        task: "T7".to_owned(),
        session: "T7-builder-04".to_owned(),
    }
}

fn codegraph() -> BuiltinServer {
    BuiltinServer::CodeGraph {
        program: PathBuf::from("/usr/local/bin/codegraph"),
        worktree: PathBuf::from("/work/tree with space"),
    }
}

#[test]
fn no_built_in_server_renders_an_empty_set() {
    assert_eq!(mcp_servers(&[]), json!({"mcpServers": {}}));
}

#[test]
fn the_team_server_runs_team_mcp_for_the_task_and_session() {
    assert_eq!(
        mcp_servers(&[team()]),
        json!({"mcpServers": {
            "team": {
                "command": "/code/bin/team",
                "args": ["mcp", "--task", "T7", "--session", "T7-builder-04"]
            }
        }})
    );
}

#[test]
fn the_codegraph_server_serves_the_worktree_always_loaded_with_telemetry_off() {
    assert_eq!(
        mcp_servers(&[codegraph()]),
        json!({"mcpServers": {
            "codegraph": {
                "command": "/usr/local/bin/codegraph",
                "args": ["serve", "--mcp", "--path", "/work/tree with space", "--no-telemetry"],
                "env": {"CODEGRAPH_TELEMETRY": "0", "DO_NOT_TRACK": "1"},
                "alwaysLoad": true
            }
        }})
    );
}

#[test]
fn both_servers_render_side_by_side() {
    assert_eq!(
        mcp_servers(&[team(), codegraph()]),
        json!({"mcpServers": {
            "team": {
                "command": "/code/bin/team",
                "args": ["mcp", "--task", "T7", "--session", "T7-builder-04"]
            },
            "codegraph": {
                "command": "/usr/local/bin/codegraph",
                "args": ["serve", "--mcp", "--path", "/work/tree with space", "--no-telemetry"],
                "env": {"CODEGRAPH_TELEMETRY": "0", "DO_NOT_TRACK": "1"},
                "alwaysLoad": true
            }
        }})
    );
}
