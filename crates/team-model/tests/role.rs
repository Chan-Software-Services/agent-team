#![cfg(test)]
#![allow(
    clippy::unreachable,
    reason = "a failed expectation is the test's report"
)]

use std::fs;
use std::path::Path;

use serde_json::json;
use team_model::event::EventKind;
use team_model::role::Role;

fn prompts() -> Vec<String> {
    let mut names: Vec<String> =
        fs::read_dir(Path::new(env!("CARGO_MANIFEST_DIR")).join("../../roles"))
            .expect("the role prompts")
            .map(|entry| entry.expect("an entry").path())
            .filter(|path| path.extension().is_some_and(|extension| extension == "md"))
            .filter_map(|path| path.file_stem()?.to_str().map(str::to_owned))
            .collect();
    names.sort();
    names
}

#[test]
fn a_role_is_each_role_prompt_and_nothing_else() {
    let prompts = prompts();
    let mut choices = Role::CHOICES.to_vec();
    choices.sort_unstable();
    assert_eq!(choices, prompts);
    assert_eq!(Role::ALL.len(), prompts.len());
    for word in prompts.iter().map(String::as_str) {
        let role = Role::from_word(word).expect(word);
        assert_eq!(role.word(), word);
        assert_eq!(role.to_string(), word);
        assert_eq!(serde_json::to_value(role).ok(), Some(json!(word)));
        assert_eq!(serde_json::from_value::<Role>(json!(word)).ok(), Some(role));
    }
    for word in ["", "Builder", " builder", "worker", "user", "owner"] {
        assert_eq!(Role::from_word(word), None, "{word:?}");
        assert!(
            serde_json::from_value::<Role>(json!(word)).is_err(),
            "{word:?}"
        );
    }
}

#[test]
fn only_the_roles_a_task_launches_and_reads_code_say_so() {
    let launched: Vec<&str> = Role::ALL
        .iter()
        .filter(|role| role.is_launched_in_a_task())
        .map(|role| role.word())
        .collect();
    assert_eq!(launched, ["planner", "builder", "reviewer", "ops", "topic"]);
    let reading: Vec<&str> = Role::ALL
        .iter()
        .filter(|role| role.reads_code())
        .map(|role| role.word())
        .collect();
    assert_eq!(reading, ["planner", "builder", "reviewer"]);
}

#[test]
fn a_launch_line_reads_with_a_role_of_a_prompt_and_not_with_another() {
    let line =
        |role: &str| json!({"role": role, "session": "aaaa1111", "worktree": "/w", "toolkits": []});
    for word in prompts().iter().map(String::as_str) {
        let read = EventKind::read("launch", &line(word));
        let Ok(EventKind::Launch(launch)) = read else {
            unreachable!("{word} does not read: {read:?}");
        };
        assert_eq!(launch.role.word(), word);
    }
    for word in ["worker", "Builder", "", "user"] {
        assert!(EventKind::read("launch", &line(word)).is_err(), "{word:?}");
    }
}
