#![cfg(test)]

use team_api::verbs::{Method, Target};
use team_model::authority::Verb;
use team_model::ids::TaskId;

fn report() -> Target {
    Target::ReportShow {
        task: TaskId::new("T12").expect("task"),
        id: "20261202T101500Z-0a1b2c".to_owned(),
    }
}

fn every_target() -> Vec<Target> {
    vec![
        Target::Of(Verb::Hello),
        Target::Of(Verb::Append),
        Target::Of(Verb::Status),
        Target::Of(Verb::Sessions),
        report(),
        Target::Of(Verb::Uptake),
        Target::Of(Verb::Report),
        Target::Of(Verb::LeaseStatus),
        Target::Of(Verb::LeaseCheck),
        Target::Of(Verb::LeaseTake),
        Target::Of(Verb::LeaseRenew),
        Target::Of(Verb::LeaseRelease),
        Target::Of(Verb::LeaseAnchor),
        Target::Of(Verb::Events),
        Target::DoorResult {
            id: "job-7".to_owned(),
        },
        Target::Of(Verb::Post),
        Target::Of(Verb::ConversationOpen),
        Target::Of(Verb::ConversationArchive),
        Target::Of(Verb::Ask),
        Target::Of(Verb::AnswerAsk),
        Target::Of(Verb::ReadWord),
        Target::Of(Verb::LogWord),
        Target::Of(Verb::ListInbox),
        Target::Of(Verb::AdoptInbox),
        Target::Of(Verb::PostInbox),
        Target::Of(Verb::OweAdd),
        Target::Of(Verb::OweDone),
        Target::Of(Verb::OweRenew),
        Target::Of(Verb::OweList),
        Target::Of(Verb::NoticeJudge),
        Target::Of(Verb::NoticeList),
        Target::Of(Verb::UptimeStatus),
        Target::Of(Verb::UptimeRun),
        Target::Of(Verb::Queue),
        Target::Of(Verb::QueuePropose),
        Target::Of(Verb::QueueAmend),
        Target::Of(Verb::QueueReady),
        Target::Of(Verb::QueueApprove),
        Target::Of(Verb::QueueDrop),
        Target::Of(Verb::QueueTake),
        Target::Of(Verb::QueueSet),
        Target::Of(Verb::QueueTidy),
        Target::Of(Verb::QueueImport),
        Target::Of(Verb::FindingsRecord),
        Target::Of(Verb::FindingsTriage),
        Target::Of(Verb::FindingsList),
        Target::Of(Verb::FindingsNumbers),
        Target::Of(Verb::FindingsLook),
        Target::Of(Verb::FindingsApply),
        Target::Of(Verb::MemoryCollect),
        Target::Of(Verb::MemoryList),
        Target::Of(Verb::MemoryDue),
        Target::Of(Verb::MemoryApprove),
        Target::Of(Verb::MemoryDrop),
        Target::Of(Verb::MemoryRegroup),
        Target::Of(Verb::MemoryRevise),
        Target::Of(Verb::MemoryTicket),
        Target::Of(Verb::ConsultRecord),
        Target::Of(Verb::ConsultList),
        Target::Of(Verb::ConsultCheck),
        Target::Of(Verb::ZoneSet),
        Target::Of(Verb::DayList),
        Target::Of(Verb::DayAdd),
        Target::Of(Verb::DayDone),
        Target::Of(Verb::DayKeep),
        Target::Of(Verb::DayDrop),
        Target::Of(Verb::DayDate),
        Target::Of(Verb::PreferencePropose),
        Target::Of(Verb::PreferenceSettle),
        Target::Of(Verb::PreferenceList),
    ]
}

#[test]
fn each_verb_has_the_specs_method_and_path() {
    let routes: Vec<(Verb, Method, String)> = every_target()
        .iter()
        .map(|target| (target.verb(), target.method(), target.path()))
        .collect();
    assert_eq!(
        routes,
        [
            (Verb::Hello, Method::Get, "/v1/hello"),
            (Verb::Append, Method::Post, "/v1/ledger/append"),
            (Verb::Status, Method::Get, "/v1/status"),
            (Verb::Sessions, Method::Get, "/v1/sessions"),
            (
                Verb::ReportShow,
                Method::Get,
                "/v1/reports/T12/20261202T101500Z-0a1b2c"
            ),
            (Verb::Uptake, Method::Post, "/v1/uptake"),
            (Verb::Report, Method::Post, "/v1/reports"),
            (Verb::LeaseStatus, Method::Get, "/v1/lease/status"),
            (Verb::LeaseCheck, Method::Get, "/v1/lease/check"),
            (Verb::LeaseTake, Method::Post, "/v1/lease/take"),
            (Verb::LeaseRenew, Method::Post, "/v1/lease/renew"),
            (Verb::LeaseRelease, Method::Post, "/v1/lease/release"),
            (Verb::LeaseAnchor, Method::Post, "/v1/lease/anchor"),
            (Verb::Events, Method::Get, "/v1/events"),
            (Verb::DoorResult, Method::Post, "/v1/door/jobs/job-7"),
            (Verb::Post, Method::Post, "/v1/posts"),
            (
                Verb::ConversationOpen,
                Method::Post,
                "/v1/conversations/open"
            ),
            (
                Verb::ConversationArchive,
                Method::Post,
                "/v1/conversations/archive"
            ),
            (Verb::Ask, Method::Post, "/v1/asks"),
            (Verb::AnswerAsk, Method::Post, "/v1/answers"),
            (Verb::ReadWord, Method::Post, "/v1/words/read"),
            (Verb::LogWord, Method::Post, "/v1/words/log"),
            (Verb::ListInbox, Method::Get, "/v1/inbox"),
            (Verb::AdoptInbox, Method::Post, "/v1/inbox/adopt"),
            (Verb::PostInbox, Method::Post, "/v1/inbox/post"),
            (Verb::OweAdd, Method::Post, "/v1/owes"),
            (Verb::OweDone, Method::Post, "/v1/owes/done"),
            (Verb::OweRenew, Method::Post, "/v1/owes/renew"),
            (Verb::OweList, Method::Get, "/v1/owes"),
            (Verb::NoticeJudge, Method::Post, "/v1/notices/judge"),
            (Verb::NoticeList, Method::Get, "/v1/notices"),
            (Verb::UptimeStatus, Method::Get, "/v1/uptime"),
            (Verb::UptimeRun, Method::Post, "/v1/uptime/run"),
            (Verb::Queue, Method::Get, "/v1/queue"),
            (Verb::QueuePropose, Method::Post, "/v1/queue/propose"),
            (Verb::QueueAmend, Method::Post, "/v1/queue/amend"),
            (Verb::QueueReady, Method::Post, "/v1/queue/ready"),
            (Verb::QueueApprove, Method::Post, "/v1/queue/approve"),
            (Verb::QueueDrop, Method::Post, "/v1/queue/drop"),
            (Verb::QueueTake, Method::Post, "/v1/queue/take"),
            (Verb::QueueSet, Method::Post, "/v1/queue/set"),
            (Verb::QueueTidy, Method::Post, "/v1/queue/tidy"),
            (Verb::QueueImport, Method::Post, "/v1/queue/import"),
            (Verb::FindingsRecord, Method::Post, "/v1/findings/record"),
            (Verb::FindingsTriage, Method::Post, "/v1/findings/triage"),
            (Verb::FindingsList, Method::Get, "/v1/findings"),
            (Verb::FindingsNumbers, Method::Get, "/v1/findings/numbers",),
            (Verb::FindingsLook, Method::Get, "/v1/findings/look"),
            (Verb::FindingsApply, Method::Post, "/v1/findings/apply"),
            (Verb::MemoryCollect, Method::Post, "/v1/memory/collect"),
            (Verb::MemoryList, Method::Get, "/v1/memory"),
            (Verb::MemoryDue, Method::Get, "/v1/memory/due"),
            (Verb::MemoryApprove, Method::Post, "/v1/memory/approve"),
            (Verb::MemoryDrop, Method::Post, "/v1/memory/drop"),
            (Verb::MemoryRegroup, Method::Post, "/v1/memory/regroup"),
            (Verb::MemoryRevise, Method::Post, "/v1/memory/revise"),
            (Verb::MemoryTicket, Method::Post, "/v1/memory/ticket"),
            (Verb::ConsultRecord, Method::Post, "/v1/consults/record"),
            (Verb::ConsultList, Method::Get, "/v1/consults"),
            (Verb::ConsultCheck, Method::Post, "/v1/consults/check"),
            (Verb::ZoneSet, Method::Post, "/v1/zone/set"),
            (Verb::DayList, Method::Get, "/v1/day"),
            (Verb::DayAdd, Method::Post, "/v1/day/add"),
            (Verb::DayDone, Method::Post, "/v1/day/done"),
            (Verb::DayKeep, Method::Post, "/v1/day/keep"),
            (Verb::DayDrop, Method::Post, "/v1/day/drop"),
            (Verb::DayDate, Method::Post, "/v1/day/date"),
            (
                Verb::PreferencePropose,
                Method::Post,
                "/v1/preferences/propose"
            ),
            (
                Verb::PreferenceSettle,
                Method::Post,
                "/v1/preferences/settle"
            ),
            (Verb::PreferenceList, Method::Get, "/v1/preferences"),
        ]
        .map(|(verb, method, path)| (verb, method, path.to_owned()))
    );
}

#[test]
fn every_verb_has_a_target() {
    let verbs: Vec<Verb> = every_target().iter().map(Target::verb).collect();
    assert_eq!(verbs, Verb::ALL);
}

#[test]
fn each_route_parses_back_to_its_target() {
    for target in every_target() {
        assert_eq!(
            Target::parse(target.method(), &target.path()),
            Some(target.clone()),
            "{}",
            target.path()
        );
    }
}

#[test]
fn a_route_under_another_method_or_path_is_none() {
    let misses = [
        (Method::Post, "/v1/hello"),
        (Method::Get, "/v1/ledger/append"),
        (Method::Get, "/v2/status"),
        (Method::Get, "/v1/status/"),
        (Method::Get, "/v1/reports"),
        (Method::Post, "/v1/reports/"),
        (Method::Post, "/v1/reports/T12/r-1"),
        (Method::Get, "/v1/reports/T12"),
        (Method::Get, "/v1/reports/T12/"),
        (Method::Get, "/v1/reports/T12/a/b"),
        (Method::Get, "/v1/reports/x12/r-1"),
        (Method::Get, "/v1/reports/team/r-1"),
        (Method::Get, "/v1/reports/T12/.."),
        (Method::Get, "/v1/reports/T12/r%201"),
        (Method::Post, "/v1/events"),
        (Method::Get, "/v1/events/"),
        (Method::Get, "/v1/door/jobs/job-7"),
        (Method::Post, "/v1/door/jobs/"),
        (Method::Post, "/v1/door/jobs/a/b"),
        (Method::Post, "/v1/door/jobs/.."),
        (Method::Post, "/v1/door/jobs/a%20b"),
        (Method::Get, "/v1/posts"),
        (Method::Get, "/v1/asks"),
        (Method::Get, "/v1/words/read"),
        (Method::Post, "/v1/words"),
        (Method::Post, "/v1/inbox"),
        (Method::Get, "/v1/inbox/adopt"),
        (Method::Get, "/v1/inbox/post"),
        (Method::Get, "/v1/inbox/"),
        (Method::Get, "/v1/owes/done"),
        (Method::Post, "/v1/owes/"),
        (Method::Post, "/v1/notices"),
        (Method::Get, "/v1/notices/judge"),
        (Method::Post, "/v1/queue"),
        (Method::Get, "/v1/queue/propose"),
        (Method::Get, "/v1/queue/amend"),
        (Method::Get, "/v1/queue/ready"),
        (Method::Get, "/v1/queue/approve"),
        (Method::Get, "/v1/queue/drop"),
        (Method::Get, "/v1/queue/take"),
        (Method::Get, "/v1/queue/set"),
        (Method::Get, "/v1/queue/tidy"),
        (Method::Get, "/v1/queue/import"),
        (Method::Get, "/v1/findings/record"),
        (Method::Get, "/v1/findings/triage"),
        (Method::Post, "/v1/findings"),
        (Method::Get, "/v1/memory/collect"),
        (Method::Post, "/v1/memory"),
        (Method::Get, "/v1/memory/approve"),
        (Method::Get, "/v1/memory/drop"),
        (Method::Get, "/v1/memory/ticket"),
        (Method::Get, "/v1/queue/"),
        (Method::Get, "/v1/findings/"),
        (Method::Get, "/v1/memory/"),
        (Method::Post, "/v1/lease/status"),
        (Method::Get, "/v1/lease/take"),
        (Method::Post, "/v1/lease"),
        (Method::Post, "/v1/preferences"),
        (Method::Get, "/v1/preferences/propose"),
        (Method::Get, "/v1/preferences/settle"),
        (Method::Get, "/v1/preferences/"),
        (Method::Get, "/v1/reports/{task}/{id}"),
        (Method::Post, "/v1/door/jobs/{id}"),
    ];
    for (method, path) in misses {
        assert_eq!(Target::parse(method, path), None, "{method} {path}");
    }
}

#[test]
fn the_events_stream_is_under_v1() {
    assert_eq!(Target::Of(Verb::Events).path(), "/v1/events");
}

#[test]
fn a_method_reads_from_its_wire_name() {
    assert_eq!(Method::from_wire("GET"), Some(Method::Get));
    assert_eq!(Method::from_wire("POST"), Some(Method::Post));
    assert_eq!(Method::from_wire("PUT"), None);
    assert_eq!(Method::Get.to_string(), "GET");
}
