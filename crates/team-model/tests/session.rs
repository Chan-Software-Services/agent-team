#![cfg(test)]

use proptest::prelude::*;
use serde_json::{Value, json};
use team_model::event::{Event, EventKind, Recorded};
use team_model::ids::{TaskId, Ts};
use team_model::role::Role;
use team_model::session::{
    SessionInput, SessionLife, SessionRef, Sessions, TABLE, TaskSession, transition,
};

fn event(task: &str, kind: &str, fields: &Value) -> Event {
    Event {
        ts: Ts::new("2026-12-04T10:00:00Z").expect("a ts"),
        task: TaskId::new(task).expect("a task id"),
        writer: Recorded::NotRecorded,
        kind: EventKind::read(kind, fields).expect("the event's fields"),
    }
}

fn launch(task: &str, session: &str, role: &str, ticket: Option<&str>, brief: &str) -> Event {
    let mut fields = json!({
        "role": role,
        "session": session,
        "worktree": format!("/w/{session}"),
        "toolkits": [],
        "project": "agent-team",
        "brief": brief,
    });
    if let (Some(ticket), Some(object)) = (ticket, fields.as_object_mut()) {
        object.insert("ticket".to_owned(), json!(ticket));
    }
    event(task, "launch", &fields)
}

fn stowed(task: &str) -> Event {
    event(
        task,
        "stowed",
        &json!({"machine": "m", "worktrees": [], "roles": []}),
    )
}

fn closed(task: &str) -> Event {
    event(task, "closed", &json!({}))
}

fn froms() -> Vec<Option<SessionLife>> {
    std::iter::once(None)
        .chain(SessionLife::ALL.iter().copied().map(Some))
        .collect()
}

fn lives(sessions: &Sessions) -> Vec<(String, String, SessionLife)> {
    sessions
        .all()
        .iter()
        .map(|known| (known.task.to_string(), known.session.clone(), known.life))
        .collect()
}

#[test]
fn the_table_has_one_row_for_each_life_and_input_and_names_every_life_and_input() {
    assert_eq!(TABLE.len(), froms().len() * SessionInput::ALL.len());
    for from in froms() {
        for input in SessionInput::ALL {
            let rows = TABLE
                .iter()
                .filter(|row| row.from == from && row.input == *input)
                .count();
            assert_eq!(rows, 1, "{from:?} {input:?}");
        }
    }
    for life in SessionLife::ALL {
        assert!(TABLE.iter().any(|row| row.to == Some(*life)), "{life:?}");
        assert_eq!(SessionLife::from_name(life.name()), Some(*life));
    }
    for input in SessionInput::ALL {
        assert_eq!(SessionInput::from_name(input.name()), Some(*input));
    }
    assert_eq!(
        SessionLife::ALL
            .iter()
            .map(|life| life.name())
            .collect::<Vec<_>>(),
        ["launched", "resumed", "stowed", "ended"]
    );
}

#[test]
fn each_transition_of_the_session_machine() {
    let rows: Vec<String> = froms()
        .into_iter()
        .flat_map(|from| {
            SessionInput::ALL.iter().map(move |input| {
                format!(
                    "{} {} {}",
                    from.map_or("unlaunched", SessionLife::name),
                    input.name(),
                    transition(from, *input)
                        .expect("a row")
                        .map_or("unlaunched", SessionLife::name)
                )
            })
        })
        .collect();
    assert_eq!(
        rows,
        [
            "unlaunched launch launched",
            "unlaunched resume resumed",
            "unlaunched stow unlaunched",
            "unlaunched close unlaunched",
            "unlaunched supersede unlaunched",
            "launched launch launched",
            "launched resume resumed",
            "launched stow stowed",
            "launched close ended",
            "launched supersede ended",
            "resumed launch launched",
            "resumed resume resumed",
            "resumed stow stowed",
            "resumed close ended",
            "resumed supersede ended",
            "stowed launch launched",
            "stowed resume resumed",
            "stowed stow stowed",
            "stowed close ended",
            "stowed supersede ended",
            "ended launch launched",
            "ended resume resumed",
            "ended stow ended",
            "ended close ended",
            "ended supersede ended",
        ]
    );
}

#[test]
fn a_launch_is_resumed_when_its_brief_s_name_starts_resume() {
    let cases = [
        ("brief-build-09", SessionInput::Launch),
        ("brief-resume-build-09", SessionInput::Resume),
        ("brief-resume-planner", SessionInput::Resume),
        ("resume-reviewer", SessionInput::Resume),
        ("brief-rereview-03", SessionInput::Launch),
        ("brief-review", SessionInput::Launch),
        ("brief-", SessionInput::Launch),
    ];
    for (brief, input) in cases {
        assert_eq!(SessionInput::of_brief(Some(brief)), input, "{brief}");
    }
    assert_eq!(SessionInput::of_brief(None), SessionInput::Launch);
}

#[test]
fn a_launch_holds_its_fields_and_a_later_launch_of_the_same_role_ticket_and_project_ends_it() {
    let events = [
        launch("T7", "aaaa1111", "builder", Some("01"), "brief-build-01"),
        launch("T7", "bbbb2222", "builder", Some("02"), "brief-build-02"),
        launch("T7", "cccc3333", "reviewer", None, "brief-review"),
        launch("T8", "dddd4444", "builder", Some("01"), "brief-build-01"),
        event("T7", "failed", &json!({"reason": "x"})),
        launch(
            "T7",
            "eeee5555",
            "builder",
            Some("01"),
            "brief-resume-build-01",
        ),
    ];
    let sessions = Sessions::fold(&events);
    assert_eq!(
        lives(&sessions),
        [
            ("T7".to_owned(), "aaaa1111".to_owned(), SessionLife::Ended),
            (
                "T7".to_owned(),
                "bbbb2222".to_owned(),
                SessionLife::Launched
            ),
            (
                "T7".to_owned(),
                "cccc3333".to_owned(),
                SessionLife::Launched
            ),
            (
                "T8".to_owned(),
                "dddd4444".to_owned(),
                SessionLife::Launched
            ),
            ("T7".to_owned(), "eeee5555".to_owned(), SessionLife::Resumed),
        ]
    );
    assert_eq!(
        sessions.all().last(),
        Some(&TaskSession {
            task: TaskId::new("T7").expect("a task id"),
            session: "eeee5555".to_owned(),
            role: Role::Builder,
            ticket: Some("01".to_owned()),
            worktree: "/w/eeee5555".to_owned(),
            project: Some("agent-team".to_owned()),
            brief: Some("brief-resume-build-01".to_owned()),
            life: SessionLife::Resumed,
        })
    );
    assert_eq!(
        sessions
            .standing()
            .map(|known| known.session.as_str())
            .collect::<Vec<_>>(),
        ["bbbb2222", "cccc3333", "dddd4444", "eeee5555"]
    );
    let mut other_project = launch("T7", "gggg7777", "reviewer", None, "brief-review");
    if let EventKind::Launch(launch) = &mut other_project.kind {
        launch.project = Some("other".to_owned());
    }
    let projects = Sessions::fold(&[
        launch("T7", "cccc3333", "reviewer", None, "brief-review"),
        other_project,
    ]);
    assert_eq!(
        lives(&projects),
        [
            (
                "T7".to_owned(),
                "cccc3333".to_owned(),
                SessionLife::Launched
            ),
            (
                "T7".to_owned(),
                "gggg7777".to_owned(),
                SessionLife::Launched
            ),
        ],
        "a launch in another of the task's projects ends no session of this one"
    );
    let reviewer = Sessions::fold(&[
        launch("T7", "cccc3333", "reviewer", None, "brief-review"),
        launch("T7", "ffff6666", "reviewer", None, "brief-rereview-01"),
    ]);
    assert_eq!(
        lives(&reviewer),
        [
            ("T7".to_owned(), "cccc3333".to_owned(), SessionLife::Ended),
            (
                "T7".to_owned(),
                "ffff6666".to_owned(),
                SessionLife::Launched
            ),
        ]
    );
}

#[test]
fn a_launch_ends_the_earlier_session_of_its_own_task_role_ticket_and_project_and_of_no_other_task()
{
    let sessions = Sessions::fold(&[
        launch("T7", "aaaa1111", "builder", Some("01"), "brief-build-01"),
        launch("T8", "bbbb2222", "builder", Some("01"), "brief-build-01"),
        launch("T70", "cccc3333", "builder", Some("01"), "brief-build-01"),
        launch("T7", "dddd4444", "builder", Some("01"), "brief-build-01"),
        launch("T8", "eeee5555", "builder", Some("01"), "brief-build-01"),
        launch("T7", "ffff6666", "builder", Some("02"), "brief-build-02"),
    ]);
    assert_eq!(
        lives(&sessions),
        [
            ("T7".to_owned(), "aaaa1111".to_owned(), SessionLife::Ended),
            ("T8".to_owned(), "bbbb2222".to_owned(), SessionLife::Ended),
            (
                "T70".to_owned(),
                "cccc3333".to_owned(),
                SessionLife::Launched
            ),
            (
                "T7".to_owned(),
                "dddd4444".to_owned(),
                SessionLife::Launched
            ),
            (
                "T8".to_owned(),
                "eeee5555".to_owned(),
                SessionLife::Launched
            ),
            (
                "T7".to_owned(),
                "ffff6666".to_owned(),
                SessionLife::Launched
            ),
        ]
    );
}

#[test]
fn a_stow_stows_and_a_close_ends_every_session_of_its_task_only() {
    let mut sessions = Sessions::fold(&[
        launch("T7", "aaaa1111", "builder", Some("01"), "brief-build-01"),
        launch("T7", "cccc3333", "reviewer", None, "brief-review"),
        launch("T8", "dddd4444", "builder", Some("01"), "brief-build-01"),
    ]);
    sessions.apply(&stowed("T7")).expect("a stow");
    assert_eq!(
        lives(&sessions)
            .into_iter()
            .map(|(_, _, life)| life)
            .collect::<Vec<_>>(),
        [
            SessionLife::Stowed,
            SessionLife::Stowed,
            SessionLife::Launched
        ]
    );
    sessions
        .apply(&launch(
            "T7",
            "aaaa9999",
            "builder",
            Some("01"),
            "brief-resume-build-01",
        ))
        .expect("a launch");
    sessions.apply(&closed("T7")).expect("a close");
    sessions.apply(&stowed("T7")).expect("a stow");
    assert_eq!(
        lives(&sessions)
            .into_iter()
            .map(|(_, _, life)| life)
            .collect::<Vec<_>>(),
        [
            SessionLife::Ended,
            SessionLife::Ended,
            SessionLife::Launched,
            SessionLife::Ended
        ]
    );
    assert_eq!(
        sessions
            .standing()
            .map(|known| known.session.as_str())
            .collect::<Vec<_>>(),
        ["dddd4444"]
    );
    assert_eq!(
        sessions.life(&TaskId::new("T7").expect("a task id"), "aaaa9999"),
        Some(SessionLife::Ended)
    );
    assert_eq!(
        sessions.life(&TaskId::new("T9").expect("a task id"), "aaaa9999"),
        None
    );
}

#[derive(Debug, Clone, Copy)]
struct Seat {
    task: &'static str,
    session: &'static str,
    role: &'static str,
    ticket: Option<&'static str>,
}

const SEATS: [Seat; 4] = [
    Seat {
        task: "T1",
        session: "aaaa0000",
        role: "builder",
        ticket: Some("01"),
    },
    Seat {
        task: "T1",
        session: "bbbb0000",
        role: "builder",
        ticket: Some("01"),
    },
    Seat {
        task: "T1",
        session: "cccc0000",
        role: "reviewer",
        ticket: None,
    },
    Seat {
        task: "T2",
        session: "dddd0000",
        role: "builder",
        ticket: Some("01"),
    },
];

fn moved(life: Option<SessionLife>, input: SessionInput) -> Option<SessionLife> {
    TABLE
        .iter()
        .find(|row| row.from == life && row.input == input)
        .and_then(|row| row.to)
}

proptest! {
    #[test]
    fn the_machine_moves_only_along_its_table(
        steps in prop::collection::vec((0..4usize, 0..SEATS.len()), 0..60),
    ) {
        let mut sessions = Sessions::new();
        let mut model: Vec<Option<SessionLife>> = vec![None; SEATS.len()];
        for (kind, which) in steps {
            let seat = SEATS[which];
            match kind {
                0 | 1 => {
                    let (brief, input) = if kind == 0 {
                        ("brief-build", SessionInput::Launch)
                    } else {
                        ("brief-resume-build", SessionInput::Resume)
                    };
                    sessions.apply(&launch(seat.task, seat.session, seat.role, seat.ticket, brief)).expect("a launch");
                    for (index, other) in SEATS.iter().enumerate() {
                        if index != which
                            && other.task == seat.task
                            && other.role == seat.role
                            && other.ticket == seat.ticket
                        {
                            model[index] = moved(model[index], SessionInput::Supersede);
                        }
                    }
                    model[which] = moved(model[which], input);
                }
                _ => {
                    let (event, input) = if kind == 2 {
                        (stowed(seat.task), SessionInput::Stow)
                    } else {
                        (closed(seat.task), SessionInput::Close)
                    };
                    sessions.apply(&event).expect("a stow or a close");
                    for (index, other) in SEATS.iter().enumerate() {
                        if other.task == seat.task {
                            model[index] = moved(model[index], input);
                        }
                    }
                }
            }
            for (seat, life) in SEATS.iter().zip(&model) {
                let task = TaskId::new(seat.task).expect("a task id");
                prop_assert_eq!(sessions.life(&task, seat.session), *life);
            }
        }
        let standing: Vec<&str> = sessions.standing().map(|known| known.session.as_str()).collect();
        for (seat, life) in SEATS.iter().zip(&model) {
            let holds = life.is_some_and(|life| life != SessionLife::Ended);
            prop_assert_eq!(standing.contains(&seat.session), holds);
        }
    }
}

#[test]
fn a_session_ref_names_an_id_equal_to_it_or_one_it_begins_when_it_is_eight_characters_or_more() {
    let long = "0b5e7a1d-2c3d-4e5f-8a9b-0c1d2e3f4a5b";
    assert!(SessionRef::new(long).names(long));
    assert!(SessionRef::new("0b5e7a1d").names(long));
    assert!(SessionRef::new("0b5e7a1d-2c").names(long));
    assert!(SessionRef::new("0b5e7a1d").names("0b5e7a1d"));
    assert!(!SessionRef::new("0b5e7a1e").names(long));
    assert!(!SessionRef::new("").names(long));
    assert!(!SessionRef::new("").names(""));
}

#[test]
fn a_session_ref_under_eight_characters_names_only_an_equal_id() {
    let long = "b1234567-2c3d-4e5f-8a9b-0c1d2e3f4a5b";
    for launch in ["b", "b1", "b123", "b123456"] {
        assert!(!SessionRef::new(launch).names(long), "{launch}");
        assert!(SessionRef::new(launch).names(launch), "{launch}");
    }
    assert!(SessionRef::new("b1234567").names(long));
}
