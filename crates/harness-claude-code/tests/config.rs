use std::path::PathBuf;

use harness_claude_code::config::mcp_servers;
use serde_json::json;
use team_model::builtin_servers::{BuiltinServer, Place};

fn team(launcher: &str, place: Option<Place>) -> BuiltinServer {
    BuiltinServer::Team {
        launcher: PathBuf::from(launcher),
        task: "T7".to_owned(),
        session: "T7-builder-04".to_owned(),
        place,
    }
}

#[test]
fn no_built_in_server_renders_an_empty_set() {
    assert_eq!(mcp_servers(&[]), json!({"mcpServers": {}}));
}

#[test]
fn the_team_server_runs_team_mcp_for_the_task_and_session() {
    assert_eq!(
        mcp_servers(&[team("/code/bin/team", None)]),
        json!({"mcpServers": {
            "team": {
                "command": "/code/bin/team",
                "args": ["mcp", "--task", "T7", "--session", "T7-builder-04"]
            }
        }})
    );
}

#[test]
fn a_launchs_project_and_worktree_follow_the_session_in_the_team_servers_arguments() {
    let place = Place {
        project: "proj".to_owned(),
        worktree: PathBuf::from("/work/a tree"),
    };
    assert_eq!(
        mcp_servers(&[team("/code/bin/team", Some(place))])["mcpServers"]["team"]["args"],
        json!([
            "mcp",
            "--task",
            "T7",
            "--session",
            "T7-builder-04",
            "--project",
            "proj",
            "--worktree",
            "/work/a tree"
        ])
    );
}

#[test]
fn a_launcher_with_a_space_a_quote_and_a_dollar_is_the_command_whole() {
    let launcher = "/code/it's a \"tree\" $HOME/bin/team";
    let rendered = mcp_servers(&[team(launcher, None)]);
    assert_eq!(rendered["mcpServers"]["team"]["command"], launcher);
}
