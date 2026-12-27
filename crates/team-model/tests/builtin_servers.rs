#![cfg(test)]

use std::path::PathBuf;

use team_model::builtin_servers::{BuiltinServer, LaunchFacts, Place, builtin_servers};
use team_model::role::Role;

#[test]
fn every_role_but_topic_gets_team_and_a_builders_alone_is_told_its_place() {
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
    let told = |place: Option<Place>| BuiltinServer::Team {
        launcher: PathBuf::from("/code/bin/team"),
        task: "T7".to_owned(),
        session: "T7-builder-04".to_owned(),
        place,
    };
    let team = told(None);
    assert_eq!(team.name(), "team");
    for (role, expected) in [
        (Role::Planner, vec![team.clone()]),
        (Role::Builder, vec![told(Some(place))]),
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
