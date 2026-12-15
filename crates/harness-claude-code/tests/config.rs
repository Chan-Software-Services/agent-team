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
fn the_codegraph_server_runs_the_launcher_in_the_worktree_through_sh_always_loaded_with_telemetry_and_watchdogs_off()
 {
    assert_eq!(
        mcp_servers(&[codegraph()]),
        json!({"mcpServers": {
            "codegraph": {
                "command": "/bin/sh",
                "args": [
                    "-c",
                    "cd -- \"$1\" && exec \"$2\" serve --mcp --path \"$1\" --no-telemetry",
                    "codegraph-serve",
                    "/work/tree with space",
                    "/usr/local/bin/codegraph"
                ],
                "env": {"CODEGRAPH_TELEMETRY": "0", "DO_NOT_TRACK": "1", "CODEGRAPH_NO_WATCHDOG": "1"},
                "timeout": 120_000,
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
                "command": "/bin/sh",
                "args": [
                    "-c",
                    "cd -- \"$1\" && exec \"$2\" serve --mcp --path \"$1\" --no-telemetry",
                    "codegraph-serve",
                    "/work/tree with space",
                    "/usr/local/bin/codegraph"
                ],
                "env": {"CODEGRAPH_TELEMETRY": "0", "DO_NOT_TRACK": "1", "CODEGRAPH_NO_WATCHDOG": "1"},
                "timeout": 120_000,
                "alwaysLoad": true
            }
        }})
    );
}

#[test]
fn a_worktree_with_a_space_a_quote_and_a_dollar_is_passed_whole_as_an_argument() {
    let worktree = "/work/it's a \"tree\" $HOME";
    let rendered = mcp_servers(&[BuiltinServer::CodeGraph {
        program: PathBuf::from("/usr/local/bin/codegraph"),
        worktree: PathBuf::from(worktree),
    }]);
    let entry = &rendered["mcpServers"]["codegraph"];
    assert_eq!(entry["args"][3], worktree);
    assert_eq!(
        entry["args"][1],
        "cd -- \"$1\" && exec \"$2\" serve --mcp --path \"$1\" --no-telemetry"
    );
}
