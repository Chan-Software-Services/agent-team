#![cfg(test)]

use team_model::authority::{
    Principal, REPORTS, SessionKind, VALIDITY, VERBS, Verb, WordKind, authorize, reporters, verbs,
};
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

const ENGINE: &[&str] = &[
    "adopt_inbox",
    "answer_ask",
    "append",
    "ask",
    "consult_check",
    "consult_list",
    "consult_record",
    "conversation_archive",
    "conversation_open",
    "day_add",
    "day_date",
    "day_done",
    "day_drop",
    "day_keep",
    "day_list",
    "door_result",
    "events",
    "findings_apply",
    "findings_list",
    "findings_look",
    "findings_numbers",
    "findings_record",
    "findings_triage",
    "hello",
    "lease_anchor",
    "lease_check",
    "lease_release",
    "lease_renew",
    "lease_status",
    "lease_take",
    "list_inbox",
    "log_word",
    "memory_approve",
    "memory_collect",
    "memory_drop",
    "memory_due",
    "memory_list",
    "memory_regroup",
    "memory_revise",
    "memory_ticket",
    "notice_judge",
    "notice_list",
    "owe_add",
    "owe_done",
    "owe_list",
    "owe_renew",
    "post",
    "post_inbox",
    "preference_list",
    "preference_propose",
    "preference_settle",
    "queue",
    "queue_amend",
    "queue_approve",
    "queue_drop",
    "queue_import",
    "queue_propose",
    "queue_ready",
    "queue_set",
    "queue_take",
    "queue_tidy",
    "read_word",
    "report",
    "report_show",
    "sessions",
    "status",
    "uptake",
    "uptime_run",
    "uptime_status",
    "zone_set",
];

const COMMAND_LINE: &[&str] = &[
    "adopt_inbox",
    "answer_ask",
    "append",
    "ask",
    "consult_check",
    "consult_list",
    "consult_record",
    "conversation_archive",
    "conversation_open",
    "day_add",
    "day_date",
    "day_done",
    "day_drop",
    "day_keep",
    "day_list",
    "events",
    "findings_apply",
    "findings_list",
    "findings_look",
    "findings_numbers",
    "findings_record",
    "findings_triage",
    "hello",
    "lease_anchor",
    "lease_check",
    "lease_release",
    "lease_renew",
    "lease_status",
    "lease_take",
    "list_inbox",
    "log_word",
    "memory_approve",
    "memory_collect",
    "memory_drop",
    "memory_due",
    "memory_list",
    "memory_regroup",
    "memory_revise",
    "memory_ticket",
    "notice_judge",
    "notice_list",
    "owe_add",
    "owe_done",
    "owe_list",
    "owe_renew",
    "post",
    "post_inbox",
    "preference_list",
    "preference_propose",
    "preference_settle",
    "queue",
    "queue_amend",
    "queue_approve",
    "queue_drop",
    "queue_import",
    "queue_propose",
    "queue_ready",
    "queue_set",
    "queue_take",
    "queue_tidy",
    "read_word",
    "report",
    "report_show",
    "sessions",
    "status",
    "uptake",
    "uptime_run",
    "uptime_status",
    "zone_set",
];

const READERS: &[&str] = &[
    "consult_check",
    "consult_list",
    "consult_record",
    "hello",
    "list_inbox",
    "notice_list",
    "owe_list",
    "preference_list",
    "queue",
    "report_show",
    "sessions",
    "status",
    "uptake",
    "uptime_status",
];

const WORK: &[&str] = &["consult_list", "consult_record", "post"];

const DOOR: &[&str] = &["door_result", "events", "hello"];

const THROUGH_DOOR: &[&str] = &[];

fn held_by(principal: &Principal) -> Vec<&'static str> {
    let mut names: Vec<&str> = Verb::ALL
        .iter()
        .copied()
        .filter(|verb| authorize(principal, *verb).is_ok())
        .map(Verb::name)
        .collect();
    names.sort_unstable();
    names
}

#[test]
fn the_engine_holds_every_verb() {
    assert_eq!(held_by(&Principal::Engine), ENGINE);
}

#[test]
fn daniel_at_the_command_line_holds_every_verb_but_door_result() {
    assert_eq!(held_by(&Principal::DanielAtCommandLine), COMMAND_LINE);
}

#[test]
fn a_judgment_session_holds_the_readers() {
    assert_eq!(
        held_by(&session(SessionKind::Judgment, "reviewer")),
        READERS
    );
}

#[test]
fn a_conversation_session_holds_the_readers() {
    assert_eq!(
        held_by(&session(SessionKind::Conversation, "assistant")),
        READERS
    );
}

#[test]
fn a_work_session_holds_post_and_the_consult_verbs() {
    assert_eq!(held_by(&session(SessionKind::Work, "builder")), WORK);
}

#[test]
fn daniel_through_the_door_holds_no_verb() {
    assert_eq!(held_by(&Principal::DanielThroughDoor), THROUGH_DOOR);
}

#[test]
fn a_door_holds_hello_events_and_door_result() {
    assert_eq!(held_by(&DISCORD), DOOR);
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
            "owe_list",
            "notice_judge",
            "notice_list",
            "uptime_status",
            "uptime_run",
            "queue",
            "queue_propose",
            "queue_amend",
            "queue_ready",
            "queue_approve",
            "queue_drop",
            "queue_take",
            "queue_set",
            "queue_tidy",
            "queue_import",
            "findings_record",
            "findings_triage",
            "findings_list",
            "findings_numbers",
            "findings_look",
            "findings_apply",
            "memory_collect",
            "memory_list",
            "memory_due",
            "memory_approve",
            "memory_drop",
            "memory_regroup",
            "memory_revise",
            "memory_ticket",
            "consult_record",
            "consult_list",
            "consult_check",
            "zone_set",
            "day_list",
            "day_add",
            "day_done",
            "day_keep",
            "day_drop",
            "day_date",
            "preference_propose",
            "preference_settle",
            "preference_list",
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
            ("owe_list", None),
            ("notice_judge", Some("judges no notice")),
            ("notice_list", None),
            ("uptime_status", None),
            ("uptime_run", Some("checks no production")),
            ("queue", None),
            ("queue_propose", Some("keeps no queue")),
            ("queue_amend", Some("keeps no queue")),
            ("queue_ready", Some("keeps no queue")),
            ("queue_approve", Some("keeps no queue")),
            ("queue_drop", Some("keeps no queue")),
            ("queue_take", Some("keeps no queue")),
            ("queue_set", Some("keeps no queue")),
            ("queue_tidy", Some("keeps no queue")),
            ("queue_import", Some("keeps no queue")),
            ("findings_record", Some("keeps no findings")),
            ("findings_triage", Some("keeps no findings")),
            ("findings_list", None),
            ("findings_numbers", None),
            ("findings_look", None),
            ("findings_apply", Some("keeps no findings")),
            ("memory_collect", Some("keeps no memory")),
            ("memory_list", None),
            ("memory_due", None),
            ("memory_approve", Some("keeps no memory")),
            ("memory_drop", Some("keeps no memory")),
            ("memory_regroup", Some("keeps no memory")),
            ("memory_revise", Some("keeps no memory")),
            ("memory_ticket", Some("keeps no memory")),
            ("consult_record", None),
            ("consult_list", None),
            ("consult_check", None),
            ("zone_set", Some("keeps no zone")),
            ("day_list", Some("keeps no day list")),
            ("day_add", Some("keeps no day list")),
            ("day_done", Some("keeps no day list")),
            ("day_keep", Some("keeps no day list")),
            ("day_drop", Some("keeps no day list")),
            ("day_date", Some("keeps no day list")),
            ("preference_propose", Some("proposes no preference")),
            ("preference_settle", Some("settles no preference")),
            ("preference_list", None),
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
        for verb in verbs(&principal).iter().copied() {
            assert_eq!(authorize(&principal, verb), Ok(()));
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
    let rows: Vec<&str> = REPORTS.iter().map(|row| row.kind).collect();
    assert_eq!(rows, team_model::report::KINDS);
    for row in REPORTS {
        let kind = row.kind;
        let expected: &[Role] = match kind {
            "ticket-done" | "review-ready" | "merged-base" | "pr" | "gate" => &[Role::Builder],
            "verdict" => &[Role::Reviewer],
            _ => Role::ALL,
        };
        assert_eq!(row.roles, expected, "{kind}");
        assert_eq!(reporters(kind), expected, "{kind}");
    }
    assert_eq!(reporters("not-a-kind"), &[] as &[Role]);
}

#[test]
fn a_report_kind_held_to_a_role_names_its_rule_and_every_other_kind_names_none() {
    for row in REPORTS {
        let held = row.roles != Role::ALL;
        assert_eq!(
            row.rule,
            held.then(|| format!("authority.reports.{}", row.kind))
                .as_deref(),
            "{}",
            row.kind
        );
        let sender_roles: Vec<Role> = Role::ALL
            .iter()
            .copied()
            .filter(|role| reporters(row.kind).contains(role))
            .collect();
        assert_eq!(sender_roles, row.roles, "{}", row.kind);
        if held {
            for other in Role::ALL.iter().filter(|role| !row.roles.contains(role)) {
                assert!(
                    !reporters(row.kind).contains(other),
                    "{other} sends {}",
                    row.kind
                );
            }
        }
    }
}

#[test]
fn each_row_of_the_verbs_table_is_one_principals_and_names_its_rule() {
    let rows: Vec<(&str, &str)> = VERBS.iter().map(|row| (row.rule, row.principal)).collect();
    assert_eq!(
        rows,
        [
            ("authority.verbs.engine", "the engine"),
            ("authority.verbs.command-line", "Daniel at the command line"),
            (
                "authority.verbs.readers",
                "a judgment or a conversation session"
            ),
            ("authority.verbs.work", "a work session"),
            ("authority.verbs.door", "a door"),
            ("authority.verbs.through-door", "Daniel through a door"),
        ]
    );
    for principal in every_principal() {
        let held = verbs(&principal);
        assert!(
            VERBS.iter().any(|row| row.verbs() == held),
            "{principal} holds a row of the table"
        );
    }
}

#[test]
fn each_word_has_a_row_of_the_validity_table_with_its_rule_and_the_words_validity() {
    let words: Vec<WordKind> = VALIDITY.iter().map(|row| row.word).collect();
    assert_eq!(words, WordKind::ALL);
    let rows: Vec<(&str, WordKind)> = VALIDITY.iter().map(|row| (row.rule, row.word)).collect();
    assert_eq!(
        rows,
        [
            ("authority.validity.merge-for-head", WordKind::MergeForHead),
            ("authority.validity.default-merge", WordKind::DefaultMerge),
            ("authority.validity.plan-approval", WordKind::PlanApproval),
            ("authority.validity.script-yes", WordKind::ScriptYes),
            (
                "authority.validity.lease-handoff-or-steal",
                WordKind::LeaseHandoffOrSteal
            ),
            ("authority.validity.ops-link", WordKind::OpsLink),
            (
                "authority.validity.permission-answer",
                WordKind::PermissionAnswer
            ),
            ("authority.validity.request-answer", WordKind::RequestAnswer),
            ("authority.validity.hold-lift", WordKind::HoldLift),
            (
                "authority.validity.default-restore",
                WordKind::DefaultRestore
            ),
            (
                "authority.validity.merge-delegation",
                WordKind::MergeDelegation
            ),
            ("authority.validity.schedule", WordKind::Schedule),
            (
                "authority.validity.proposal-approval",
                WordKind::ProposalApproval
            ),
        ]
    );
    for row in VALIDITY {
        assert_eq!(row.validity(), row.word.validity());
    }
}
