use std::path::Path;

use super::*;

const START: Moment = Moment {
    secs: 100,
    nanos: 5,
};

fn files(names: &[&str]) -> BTreeSet<String> {
    names.iter().map(|&name| name.to_owned()).collect()
}

fn said(refused: Result<(), Refusal>) -> String {
    refused.unwrap_err().said
}

fn with_whole(helper: &str, background: bool) -> State {
    let mut state = State::default();
    state.live(helper);
    state.open("toolu_1", helper, Grant::Whole, background, START);
    state
}

#[test]
fn only_a_call_of_the_helper_type_with_an_id_is_a_helper_s() {
    assert_eq!(
        Caller::of(Some("a1"), Some("lead:helper")),
        Caller::Helper("a1")
    );
    for (id, of_type) in [
        (None, None),
        (None, Some("lead:helper")),
        (Some("a1"), None),
        (Some("a1"), Some("Explore")),
        (Some("a1"), Some("lead:helper2")),
    ] {
        assert_eq!(Caller::of(id, of_type), Caller::Lead, "{id:?} {of_type:?}");
    }
}

#[test]
fn the_lead_writes_under_scratch_alone() {
    let scratch = Path::new("/w/.scratch");
    assert_eq!(
        lead_write(Path::new("/w/.scratch/task/note.md"), scratch),
        Ok(())
    );
    for path in ["/w/.scratch", "/w/.scratched/a", "/w/src/lib.rs", "/w"] {
        assert_eq!(
            said(lead_write(Path::new(path), scratch)),
            "Blocked: the lead writes no code; give this change to a helper (Agent, subagent_type lead:helper)",
            "{path}"
        );
    }
}

#[test]
fn an_agent_call_passes_for_a_plain_helper_alone() {
    assert_eq!(agent(Some("lead:helper"), None, None), Ok(()));
    for (of_type, model, isolation) in [
        (None, None, None),
        (Some("general-purpose"), None, None),
        (Some("lead:helper"), Some("opus"), None),
        (Some("lead:helper"), None, Some("worktree")),
    ] {
        assert!(agent(of_type, model, isolation).is_err());
    }
}

#[test]
fn the_mark_is_the_last_line_of_the_command() {
    for (command, expected) in [
        ("ls", "ls\n# team-agent toolu_1"),
        ("cat <<E\na\nE", "cat <<E\na\nE\n# team-agent toolu_1"),
        ("ls\n", "ls\n# team-agent toolu_1"),
        ("ls \\", "ls \\\n\n# team-agent toolu_1"),
        ("ls \\\n", "ls \\\n\n# team-agent toolu_1"),
        ("", "\n# team-agent toolu_1"),
    ] {
        assert_eq!(marked(command, "toolu_1"), expected);
    }
}

#[test]
fn a_call_id_is_a_plain_file_name() {
    assert!(call_id("toolu_01-Ab"));
    for id in ["", "../x", "a b", "a.json", "é"] {
        assert!(!call_id(id), "{id}");
    }
}

#[test]
fn a_held_file_is_refused_to_another_helper_until_its_holder_ends() {
    let mut state = State::default();
    state.write("a1", "/w/a.rs").unwrap();
    state.write("a1", "/w/a.rs").unwrap();
    state.write("a2", "/w/b.rs").unwrap();
    for path in ["/w/a.rs", "/w/a.rs/below"] {
        assert_eq!(
            said(state.write("a2", path)),
            format!(
                "Blocked: helper a1 holds {path} until it ends; work on another file, or tell the lead. The lead frees it with TaskStop a1, or, if a1 has ended, with a message to it, so that it ends again"
            )
        );
    }
    state.end("a1", 200);
    assert_eq!(state.write("a2", "/w/a.rs"), Ok(()));
}

#[test]
fn a_helper_alone_in_the_foreground_gets_the_whole_tree() {
    let mut state = State::default();
    state.write("a1", "/w/a.rs").unwrap();
    assert_eq!(state.shell("a1", false), ShellSet::Whole);
    assert_eq!(
        state.shell("a1", true),
        ShellSet::Beside(files(&["/w/a.rs"]))
    );
    state.live("a2");
    assert_eq!(
        state.shell("a1", false),
        ShellSet::Beside(files(&["/w/a.rs"]))
    );
    assert_eq!(state.shell("a2", false), ShellSet::Beside(files(&[])));
}

#[test]
fn a_running_call_of_an_ended_helper_counts_as_another_helper() {
    let mut state = State::default();
    state.write("a1", "/w/a.rs").unwrap();
    state.open(
        "toolu_1",
        "a1",
        Grant::Files(files(&["/w/a.rs"])),
        false,
        START,
    );
    state.end("a1", 200);
    assert_eq!(state.shell("a2", false), ShellSet::Beside(files(&[])));
    assert_eq!(state.write("a2", "/w/b.rs"), Ok(()));
    let refusal = state.write("a2", "/w/a.rs").unwrap_err();
    assert_eq!(
        refusal.said,
        "Blocked: a process that helper a1 left running still has /w/a.rs; have it ended"
    );
    assert_eq!(refusal.left_running_by.as_deref(), Some("toolu_1"));
    state.settled("toolu_1", []);
    assert_eq!(state.write("a2", "/w/a.rs"), Ok(()));
}

#[test]
fn nobody_else_writes_while_a_helper_has_the_whole_tree() {
    let mut state = with_whole("a1", false);
    assert_eq!(state.write("a1", "/w/a.rs"), Ok(()));
    assert_eq!(
        said(state.write("a2", "/w/b.rs")),
        "Blocked: helper a1 holds the whole tree until its shell call ends; wait for it, or tell the lead. The lead frees it with TaskStop a1, or, if a1 has ended, with a message to it, so that it ends again"
    );
    assert_eq!(state.shell("a2", false), ShellSet::LeadsAlone);
    state.returned("toolu_1", 200);
    assert_eq!(
        said(state.write("a2", "/w/b.rs")),
        "Blocked: a process that helper a1 left running still has the whole tree; have it ended"
    );
}

#[test]
fn a_whole_tree_call_leaves_its_helper_the_files_it_changed() {
    let mut state = with_whole("a1", false);
    assert_eq!(state.over(), Vec::<String>::new());
    state.returned("toolu_1", 200);
    assert_eq!(state.over(), ["toolu_1"]);
    assert_eq!(state.changes_wanted_since("toolu_1"), Some(START));
    state.settled("toolu_1", ["/w/a.rs".to_owned()]);
    assert!(state.write("a2", "/w/a.rs").is_err());
    assert_eq!(state.write("a2", "/w/b.rs"), Ok(()));
}

#[test]
fn an_ended_helper_s_call_leaves_no_holds_even_when_it_calls_again() {
    let mut state = with_whole("a1", false);
    state.end("a1", 200);
    state.live("a1");
    assert_eq!(state.changes_wanted_since("toolu_1"), None);
    assert_eq!(state.over(), ["toolu_1"]);
}

#[test]
fn a_background_call_never_seen_running_may_still_start_for_a_while() {
    let mut state = with_whole("a1", true);
    assert!(!state.may_still_start("toolu_1", 200));
    state.returned("toolu_1", 200);
    assert!(state.may_still_start("toolu_1", 229));
    assert!(!state.may_still_start("toolu_1", 230));
    state.still_running("toolu_1");
    assert!(!state.may_still_start("toolu_1", 201));

    let mut foreground = with_whole("a1", false);
    foreground.returned("toolu_1", 200);
    assert!(!foreground.may_still_start("toolu_1", 201));
}

#[test]
fn a_state_reads_back_as_it_was_written() {
    let mut state = with_whole("a1", false);
    state.write("a1", "/w/a \"b\".rs").unwrap();
    state.open(
        "toolu_2",
        "a1",
        Grant::Files(files(&["/w/a.rs"])),
        true,
        START,
    );
    state.returned("toolu_2", 200);
    state.still_running("toolu_2");
    assert_eq!(State::read(Some(state.text().as_bytes())), Ok(state));
    assert_eq!(State::read(None), Ok(State::default()));
}

#[test]
fn a_new_session_ends_every_helper_and_call_of_the_last() {
    let mut state = State::default();
    state.of_session("s1", 100);
    state.write("a1", "/w/a.rs").unwrap();
    state.open("toolu_1", "a1", Grant::Whole, true, START);
    let kept = state.clone();
    state.of_session("s1", 200);
    assert_eq!(state, kept);
    state.of_session("s2", 200);
    assert_eq!(state.over(), ["toolu_1"]);
    assert!(!state.may_still_start("toolu_1", 200));
    assert_eq!(state.changes_wanted_since("toolu_1"), None);
    assert_eq!(
        said(state.write("a2", "/w/a.rs")),
        "Blocked: a process that helper a1 left running still has the whole tree; have it ended"
    );
    state.settled("toolu_1", ["/w/a.rs".to_owned()]);
    assert_eq!(state.shell("a2", false), ShellSet::Whole);
    assert_eq!(state.write("a2", "/w/a.rs"), Ok(()));
}

#[test]
fn an_unreadable_state_is_an_error() {
    for (text, why) in [
        ("", StateError::NotJson),
        ("{", StateError::NotJson),
        ("{}", StateError::Version),
        (
            r#"{"version":2,"helpers":{},"calls":{}}"#,
            StateError::Version,
        ),
        (
            r#"{"version":1,"session":"s","helpers":{}}"#,
            StateError::Shape,
        ),
        (
            r#"{"version":1,"helpers":{},"calls":{}}"#,
            StateError::Shape,
        ),
        (
            r#"{"version":1,"session":"s","helpers":{"a":[1]},"calls":{}}"#,
            StateError::Shape,
        ),
        (
            r#"{"version":1,"session":"s","helpers":{},"calls":{"t":{}}}"#,
            StateError::Shape,
        ),
    ] {
        assert_eq!(State::read(Some(text.as_bytes())), Err(why), "{text}");
    }
}

#[test]
fn the_process_left_running_is_named_and_never_its_wrapper() {
    let table = "\
   10     1 python3 /t/confine.py run -- bash -c sleep 9 & # team-agent toolu_1
   11    10 python3 /t/confine.py run -- bash -c sleep 9 & # team-agent toolu_1
   12    11 sleep 9
   13    11 bash -c a
   second line of it
   20     1 python3 /t/confine.py run -- bash -c sleep 9 # team-agent toolu_12
   21    20 sleep 8
   30     1 sleep 7
";
    assert_eq!(left_running(table, "toolu_1"), [12, 13]);
    assert_eq!(left_running(table, "toolu_12"), [21]);
    assert_eq!(left_running(table, "toolu_3"), Vec::<u32>::new());
}

#[test]
fn a_refusal_names_the_processes_it_is_given() {
    let refusal = || Refusal::new("holds", "have it ended".to_owned());
    assert_eq!(refusal().naming(&[]).said, "Blocked: have it ended");
    assert_eq!(
        refusal().naming(&[4]).said,
        "Blocked: have it ended (process 4)"
    );
    assert_eq!(
        refusal().naming(&[4, 5]).said,
        "Blocked: have it ended (processes 4, 5)"
    );
}

#[test]
fn a_helper_does_not_write_the_confinement_directory() {
    let confinement = Path::new("/c/T1/lead");
    assert_eq!(helper_write(Path::new("/work/a.rs"), confinement), Ok(()));
    let refused = helper_write(Path::new("/c/T1/lead/lead.json"), confinement);
    assert_eq!(refused.map_err(|refusal| refusal.at), Err("path"));
}
