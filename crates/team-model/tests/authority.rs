#![cfg(test)]

use team_model::authority::{Principal, SessionKind, Verb, authorize, verbs};
use team_model::error::{Class, Error, Reason};
use team_model::ids::TaskId;

fn session(kind: SessionKind, role: &str) -> Principal {
    Principal::Session {
        kind,
        role: role.to_owned(),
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
        Principal::Door,
    ]
}

#[test]
fn each_principal_has_the_specs_verbs() {
    let table: Vec<(Principal, &[Verb])> = every_principal()
        .into_iter()
        .map(|principal| {
            let granted = verbs(&principal);
            (principal, granted)
        })
        .collect();
    assert_eq!(
        table,
        vec![
            (Principal::Engine, Verb::ALL),
            (Principal::DanielAtCommandLine, Verb::ALL),
            (
                session(SessionKind::Judgment, "reviewer"),
                &[
                    Verb::Hello,
                    Verb::Status,
                    Verb::Sessions,
                    Verb::ReportShow,
                    Verb::Uptake,
                ][..]
            ),
            (
                session(SessionKind::Conversation, "assistant"),
                &[
                    Verb::Hello,
                    Verb::Status,
                    Verb::Sessions,
                    Verb::ReportShow,
                    Verb::Uptake,
                ][..]
            ),
            (session(SessionKind::Work, "builder"), &[][..]),
            (Principal::DanielThroughDoor, &[][..]),
            (Principal::Door, &[][..]),
        ]
    );
}

#[test]
fn the_verbs_are_steps_three_five_by_their_wire_names() {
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
        (Principal::Door, Verb::ReportShow),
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
            (Class::Refused, "a door may not call report_show"),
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
        authorize(&Principal::Door, Verb::Append),
        Err(Error::refused(Reason::VerbNotGranted {
            principal: Principal::Door,
            verb: Verb::Append,
        }))
    );
}
