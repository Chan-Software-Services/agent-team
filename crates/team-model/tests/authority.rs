#![cfg(test)]

use team_model::authority::{Principal, REPORTS, SessionKind, Verb, authorize, reporters, verbs};
use team_model::error::{Class, Error, GuardReason};
use team_model::ids::{DoorKind, TaskId};
use team_model::role::Role;

fn session(kind: SessionKind, role: &str) -> Principal {
    Principal::Session {
        kind,
        role: Role::from_word(role).expect("a role"),
        task: TaskId::new("T1").ok(),
    }
}

fn every_principal() -> Vec<Principal> {
    vec![
        Principal::Engine,
        Principal::DanielAtCommandLine,
        session(SessionKind::Judgment, "reviewer"),
        session(SessionKind::Conversation, "assistant"),
        session(SessionKind::Work, "builder"),
        Principal::DanielThroughDoor,
        DISCORD,
    ]
}

const DISCORD: Principal = Principal::Door {
    kind: DoorKind::Discord,
};

const READERS: &[Verb] = &[
    Verb::Hello,
    Verb::Status,
    Verb::Sessions,
    Verb::ReportShow,
    Verb::ListInbox,
    Verb::Queue,
    Verb::NoticeList,
    Verb::Uptake,
    Verb::UptimeStatus,
];

#[test]
fn the_engine_holds_every_verb() {
    assert_eq!(verbs(&Principal::Engine), Verb::ALL);
}

#[test]
fn daniel_at_the_command_line_holds_every_verb_but_door_result() {
    let but_door_result: Vec<Verb> = Verb::ALL
        .iter()
        .copied()
        .filter(|verb| *verb != Verb::DoorResult)
        .collect();
    assert_eq!(verbs(&Principal::DanielAtCommandLine), but_door_result);
}

#[test]
fn a_judgment_session_holds_the_readers() {
    assert_eq!(verbs(&session(SessionKind::Judgment, "reviewer")), READERS);
}

#[test]
fn a_conversation_session_holds_the_readers() {
    assert_eq!(
        verbs(&session(SessionKind::Conversation, "assistant")),
        READERS
    );
}

#[test]
fn a_work_session_holds_post_alone() {
    assert_eq!(
        verbs(&session(SessionKind::Work, "builder")),
        &[Verb::Post][..]
    );
}

#[test]
fn daniel_through_the_door_holds_no_verb() {
    assert_eq!(verbs(&Principal::DanielThroughDoor), &[][..]);
}

#[test]
fn a_door_holds_hello_events_and_door_result() {
    assert_eq!(
        verbs(&DISCORD),
        &[Verb::Hello, Verb::Events, Verb::DoorResult][..]
    );
}

#[test]
fn the_verbs_are_steps_three_to_five_and_phases_two_to_fours_by_their_wire_names() {
    let names: Vec<&str> = Verb::ALL.iter().map(|verb| verb.name()).collect();
    assert_eq!(
        names,
        [
            "hello",
            "append",
            "status",
            "sessions",
            "report_show",
            "uptake",
            "report",
            "lease_status",
            "lease_check",
            "lease_take",
            "lease_renew",
            "lease_release",
            "lease_anchor",
            "events",
            "door_result",
            "post",
            "conversation_open",
            "conversation_archive",
            "ask",
            "answer_ask",
            "read_word",
            "log_word",
            "list_inbox",
            "adopt_inbox",
            "post_inbox",
            "owe_add",
            "owe_done",
            "owe_renew",
            "notice_judge",
            "notice_list",
            "uptime_status",
            "uptime_run",
            "queue",
            "queue_propose",
            "queue_amend",
            "queue_approve",
            "queue_drop",
            "queue_take",
            "queue_set",
            "queue_tidy",
            "queue_import",
            "findings_record",
            "findings_triage",
            "findings_list",
            "memory_collect",
            "memory_list",
            "memory_approve",
            "memory_drop",
            "memory_ticket",
        ]
    );
}

#[test]
fn a_verb_whose_caller_is_resolved_to_its_session_says_what_a_worker_does_not_do() {
    let table: Vec<(&str, Option<&str>)> = Verb::ALL
        .iter()
        .map(|verb| (verb.name(), verb.sender()))
        .collect();
    assert_eq!(
        table,
        [
            ("hello", None),
            ("append", None),
            ("status", None),
            ("sessions", None),
            ("report_show", None),
            ("uptake", None),
            ("report", None),
            ("lease_status", None),
            ("lease_check", None),
            ("lease_take", Some("runs no team lease take")),
            ("lease_renew", Some("runs no team lease renew")),
            ("lease_release", Some("runs no team lease release")),
            ("lease_anchor", Some("runs no team lease anchor")),
            ("events", None),
            ("door_result", None),
            ("post", Some("posts nothing")),
            ("conversation_open", Some("opens no conversation")),
            ("conversation_archive", Some("archives no conversation")),
            ("ask", Some("asks Daniel nothing in Discord")),
            ("answer_ask", Some("logs no answer of Daniel's")),
            ("read_word", Some("reads no word of Daniel's")),
            ("log_word", Some("logs no word of Daniel's")),
            ("list_inbox", None),
            ("adopt_inbox", Some("adopts no inbox")),
            ("post_inbox", Some("edits nothing in Discord")),
            ("owe_add", Some("keeps no owe")),
            ("owe_done", Some("keeps no owe")),
            ("owe_renew", Some("keeps no owe")),
            ("notice_judge", Some("judges no notice")),
            ("notice_list", None),
            ("uptime_status", None),
            ("uptime_run", Some("checks no production")),
            ("queue", None),
            ("queue_propose", Some("keeps no queue")),
            ("queue_amend", Some("keeps no queue")),
            ("queue_approve", Some("keeps no queue")),
            ("queue_drop", Some("keeps no queue")),
            ("queue_take", Some("keeps no queue")),
            ("queue_set", Some("keeps no queue")),
            ("queue_tidy", Some("keeps no queue")),
            ("queue_import", Some("keeps no queue")),
            ("findings_record", Some("keeps no findings")),
            ("findings_triage", Some("keeps no findings")),
            ("findings_list", None),
            ("memory_collect", Some("keeps no memory")),
            ("memory_list", None),
            ("memory_approve", Some("keeps no memory")),
            ("memory_drop", Some("keeps no memory")),
            ("memory_ticket", Some("keeps no memory")),
        ]
    );
}

const LEASE: [Verb; 6] = [
    Verb::LeaseStatus,
    Verb::LeaseCheck,
    Verb::LeaseTake,
    Verb::LeaseRenew,
    Verb::LeaseRelease,
    Verb::LeaseAnchor,
];

#[test]
fn daniel_at_the_command_line_holds_each_lease_verb() {
    for verb in LEASE {
        assert_eq!(authorize(&Principal::DanielAtCommandLine, verb), Ok(()));
        assert_eq!(authorize(&Principal::Engine, verb), Ok(()));
    }
}

#[test]
fn no_session_or_door_holds_a_lease_verb() {
    for principal in every_principal().into_iter().filter(|principal| {
        !matches!(
            principal,
            Principal::Engine | Principal::DanielAtCommandLine
        )
    }) {
        for verb in LEASE {
            assert!(authorize(&principal, verb).is_err(), "{principal} {verb}");
        }
    }
}

#[test]
fn a_principal_may_call_each_verb_it_holds() {
    for principal in every_principal() {
        for verb in verbs(&principal) {
            assert_eq!(authorize(&principal, *verb), Ok(()));
        }
    }
}

#[test]
fn a_verb_the_principal_lacks_is_refused_naming_both() {
    let refusals: Vec<(Class, String)> = [
        (session(SessionKind::Work, "builder"), Verb::Hello),
        (session(SessionKind::Judgment, "reviewer"), Verb::Append),
        (
            session(SessionKind::Conversation, "assistant"),
            Verb::Append,
        ),
        (Principal::DanielThroughDoor, Verb::Status),
        (DISCORD, Verb::ReportShow),
        (session(SessionKind::Work, "builder"), Verb::Uptake),
    ]
    .into_iter()
    .map(|(principal, verb)| {
        let error = authorize(&principal, verb).expect_err("refused");
        (error.class, error.to_string())
    })
    .collect();
    assert_eq!(
        refusals,
        [
            (
                Class::Refused,
                "a builder's work session may not call hello"
            ),
            (
                Class::Refused,
                "a reviewer's judgment session may not call append"
            ),
            (
                Class::Refused,
                "an assistant's conversation session may not call append"
            ),
            (
                Class::Refused,
                "a door acting for Daniel may not call status"
            ),
            (Class::Refused, "door-discord may not call report_show"),
            (
                Class::Refused,
                "a builder's work session may not call uptake"
            ),
        ]
        .map(|(class, words)| (class, words.to_owned()))
    );
}

#[test]
fn the_refusal_carries_the_principal_and_the_verb() {
    assert_eq!(
        authorize(&DISCORD, Verb::Append),
        Err(Error::from(GuardReason::VerbNotGranted {
            principal: DISCORD,
            verb: Verb::Append,
        }))
    );
}

#[test]
fn the_reports_table_has_one_row_for_each_report_kind_and_the_roles_the_spec_names() {
    let rows: Vec<&str> = REPORTS.iter().map(|(kind, _)| *kind).collect();
    assert_eq!(rows, team_model::report::KINDS);
    for (kind, roles) in REPORTS {
        let expected: &[Role] = match *kind {
            "ticket-done" | "review-ready" | "merged-base" | "pr" | "gate" => &[Role::Builder],
            "verdict" => &[Role::Reviewer],
            _ => Role::ALL,
        };
        assert_eq!(*roles, expected, "{kind}");
        assert_eq!(reporters(kind), expected, "{kind}");
    }
    assert_eq!(reporters("not-a-kind"), &[] as &[Role]);
}
