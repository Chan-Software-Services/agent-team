#![cfg(test)]

use std::path::PathBuf;

use team_model::builtin_servers::{BuiltinServer, LaunchFacts, Place, builtin_servers};
use team_model::role::Role;

#[test]
fn the_built_in_servers_are_team_for_every_role_but_topic() {
    let place = Place {
        project: "proj".to_owned(),
        worktree: PathBuf::from("/work/tree"),
    };
    let facts = LaunchFacts {
        launcher: PathBuf::from("/code/bin/team"),
        task: "T7".to_owned(),
        session: "T7-builder-04".to_owned(),
        place: Some(place.clone()),
    };
    let team = BuiltinServer::Team {
        launcher: PathBuf::from("/code/bin/team"),
        task: "T7".to_owned(),
        session: "T7-builder-04".to_owned(),
        place: Some(place),
    };
    assert_eq!(team.name(), "team");
    for (role, expected) in [
        (Role::Planner, vec![team.clone()]),
        (Role::Builder, vec![team.clone()]),
        (Role::Reviewer, vec![team.clone()]),
        (Role::Ops, vec![team.clone()]),
        (Role::Topic, vec![]),
        (Role::Coordinator, vec![team.clone()]),
        (Role::Assistant, vec![team.clone()]),
        (Role::AssistantRead, vec![team]),
    ] {
        assert_eq!(builtin_servers(role, &facts), expected, "{role:?}");
    }
}
