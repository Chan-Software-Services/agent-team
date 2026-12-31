#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

use std::path::PathBuf;

use team_api::door::{
    self, ConversationArchiveAnswer, ConversationArchiveJob, ConversationOpenAnswer,
    ConversationOpenJob, DoneAnswer, DoorAttachment, DoorChannel, DoorFailure, DoorFailureClass,
    DoorJobType, DoorMentions, DoorPlace, DoorRef, DoorWork, EditJob, FoundPlace, PlaceRole,
    PostAnswer, PostJob, PostedAttachment, ReadSourceJob, RetractJob, SourceAnswer,
};
use team_api::wire::{
    API_VERSION, DoorJob, DoorJobKind, ErrorBody, ErrorClass, ErrorEnvelope, FindingsLookQuery,
    FindingsLookQueryError, FrameFault, InboxAnswer, LeaseStatus, MemoryDueQuery, StreamFrame,
    UnreadJob, http_status, socket_path,
};
use team_model::chain::sha256_hex;
use team_model::error::{Class, Error, FileAction, IdReason, LedgerReason, PlatformReason};

#[test]
fn a_number_whose_latest_post_showed_another_item_names_nothing() {
    let listed = |shown: Option<&str>| -> InboxAnswer {
        let mut post = serde_json::json!({"number": 2, "line": "- **2** T3 b: B?"});
        if let Some(item) = shown {
            post["item"] = serde_json::json!(item);
        }
        serde_json::from_value(serde_json::json!({
            "items": [{"number": 2, "item": "request/T3/ask/c", "key": "ask T3 c", "rule": "ask",
                "task": "T3", "text": "C?", "unblocks": {"tasks": 1, "tickets": 0, "prs": 0},
                "line": "- **2** T3 c: C?", "name": "ask T3 c"}],
            "owes": [], "withdrawals": [], "ranking": "", "text": "",
            "posted": {"at": "2026-12-10T09:00:00Z", "place": "coordinator", "items": [post]},
        }))
        .expect("the answer reads")
    };
    assert_eq!(listed(Some("request/T3/ask/c")).named(2), Ok("ask T3 c"));
    assert_eq!(listed(None).named(2), Ok("ask T3 c"));
    assert_eq!(
        listed(Some("request/T3/ask/b")).named(2),
        Err("item 2 is ask T3 c now, but the list posted 2026-12-10T09:00:00Z showed it as - **2** T3 b: B?: post the list again before it is answered by number".to_owned())
    );
}

#[test]
fn each_class_has_the_specs_http_status() {
    let statuses: Vec<(Class, u16)> = Class::ALL
        .iter()
        .map(|class| (*class, http_status(*class)))
        .collect();
    assert_eq!(
        statuses,
        [
            (Class::Refused, 403),
            (Class::Conflict, 409),
            (Class::Unavailable, 503),
            (Class::Bug, 500),
        ]
    );
}

#[test]
fn each_class_has_its_wire_name() {
    let names: Vec<String> = Class::ALL
        .iter()
        .map(|class| {
            serde_json::to_value(ErrorClass::from(*class))
                .ok()
                .and_then(|value| value.as_str().map(str::to_owned))
                .unwrap_or_default()
        })
        .collect();
    assert_eq!(names, ["refused", "conflict", "unavailable", "bug"]);
}

#[test]
fn an_error_becomes_the_specs_envelope() {
    let error = Error::from(LedgerReason::LedgerLockHeld(None));
    let envelope = serde_json::to_value(ErrorEnvelope::from(&error)).expect("serializes");
    assert_eq!(
        envelope,
        serde_json::json!({"error": {
            "class": "conflict",
            "reason": "ledger_lock_held",
            "message": error.to_string(),
        }})
    );
}

fn one_of(class: Class) -> Error {
    match class {
        Class::Refused => Error::from(IdReason::InvalidTaskId("t".to_owned())),
        Class::Conflict => Error::from(LedgerReason::LedgerLockHeld(None)),
        Class::Unavailable => Error::from(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: PathBuf::from("/h/records/ledger.jsonl"),
            cause: "gone".to_owned(),
        }),
        Class::Bug => Error::from(LedgerReason::LedgerTorn(9)),
    }
}

#[test]
fn every_class_comes_back_from_its_envelope_with_its_reason_and_words() {
    for class in Class::ALL {
        let sent = one_of(*class);
        let text = serde_json::to_string(&ErrorEnvelope::from(&sent)).expect("serializes");
        let read: ErrorEnvelope = serde_json::from_str(&text).expect("parses");
        assert_eq!(Class::from(read.error.class), *class);
        assert_eq!(read.error.reason, sent.reason.id());
        assert_eq!(read.error.message, sent.to_string());
        assert_eq!(sent.exit_code(), class.exit_code());
    }
}

#[test]
fn an_envelope_with_added_keys_still_reads() {
    let read: ErrorEnvelope = serde_json::from_value(serde_json::json!({"error": {
        "class": "refused",
        "reason": "a_newer_reason",
        "message": "no",
        "hint": "added later",
    }, "trace": 1}))
    .expect("parses");
    assert_eq!(
        read,
        ErrorEnvelope {
            error: ErrorBody {
                class: ErrorClass::Refused,
                reason: "a_newer_reason".to_owned(),
                message: "no".to_owned(),
            }
        }
    );
}

#[test]
fn exit_code_follows_the_class() {
    let codes: Vec<u8> = Class::ALL
        .iter()
        .map(|class| one_of(*class).exit_code())
        .collect();
    assert_eq!(codes, [1, 75, 75, 70]);
}

#[test]
fn the_api_is_version_one() {
    assert_eq!(API_VERSION, 1);
}

#[test]
fn the_socket_is_named_by_the_canonical_homes_hash_under_the_runtime_dir() {
    let root = tempfile::tempdir().expect("tempdir");
    let home = root.path().join("records");
    std::fs::create_dir(&home).expect("home");
    let through_dot = root.path().join(".").join("records");
    let canonical = home.canonicalize().expect("canonical");
    let digest = sha256_hex(canonical.as_os_str().as_encoded_bytes());
    let runtime = PathBuf::from("/run/user/1000/agent-team");

    let path = socket_path(&runtime, &through_dot).expect("path");

    assert_eq!(path, runtime.join(format!("teamd-{}.sock", &digest[..12])));
}

#[test]
fn two_homes_never_share_a_socket() {
    let root = tempfile::tempdir().expect("tempdir");
    let first = root.path().join("a");
    let second = root.path().join("b");
    std::fs::create_dir(&first).expect("a");
    std::fs::create_dir(&second).expect("b");
    let runtime = PathBuf::from("/run/agent-team");
    assert_ne!(
        socket_path(&runtime, &first).expect("a"),
        socket_path(&runtime, &second).expect("b")
    );
}

#[test]
fn a_home_that_cannot_be_resolved_is_unavailable_naming_it() {
    let root = tempfile::tempdir().expect("tempdir");
    let missing = root.path().join("missing");
    let error = socket_path(&PathBuf::from("/run"), &missing).expect_err("refused");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(error.reason.id(), "path_unavailable");
    assert!(
        error
            .to_string()
            .starts_with(&format!("could not read {}: ", missing.display())),
        "{error}"
    );
}

#[test]
fn hello_carries_the_specs_keys() {
    let hello = team_api::wire::Hello {
        api: API_VERSION,
        team_home: PathBuf::from("/h/records"),
        machine: "home-pc".to_owned(),
        pid: 42,
        started_at: "2026-12-02T10:00:00Z".to_owned(),
        version: "0.1.0".to_owned(),
    };
    assert_eq!(
        serde_json::to_value(&hello).expect("serializes"),
        serde_json::json!({
            "api": 1,
            "team_home": "/h/records",
            "machine": "home-pc",
            "pid": 42,
            "started_at": "2026-12-02T10:00:00Z",
            "version": "0.1.0",
        })
    );
}

#[test]
fn an_append_request_takes_an_optional_key_and_wait() {
    let read: team_api::wire::AppendRequest = serde_json::from_value(serde_json::json!({
        "writer": "team-log",
        "event": {"kind": "note"},
    }))
    .expect("parses");
    assert_eq!(
        read,
        team_api::wire::AppendRequest {
            writer: "team-log".to_owned(),
            event: serde_json::json!({"kind": "note"}),
            wait_seconds: None,
            key: None,
        }
    );
}

#[test]
fn an_ask_request_carries_its_call_id_only_when_it_has_one() {
    let older = serde_json::json!({"task": "T1", "id": "q1", "file": "/q.md"});
    let read: team_api::wire::AskRequest =
        serde_json::from_value(older.clone()).expect("an ask with no call id parses");
    assert_eq!(read.call, None);
    assert_eq!(serde_json::to_value(&read).expect("writes"), older);

    let called = team_api::wire::AskRequest {
        call: Some("0123456789abcdef0123456789abcdef".to_owned()),
        ..read
    };
    let written = serde_json::to_value(&called).expect("writes");
    assert_eq!(written["call"], "0123456789abcdef0123456789abcdef");
    assert_eq!(
        serde_json::from_value::<team_api::wire::AskRequest>(written).expect("reads back"),
        called
    );
}

#[test]
fn an_append_answer_carries_the_specs_keys() {
    let answer = team_api::wire::AppendAnswer {
        push: true,
        inbox: false,
        task: "T7".to_owned(),
        kind: "note".to_owned(),
        warnings: vec!["late".to_owned()],
        already: false,
    };
    assert_eq!(
        serde_json::to_value(&answer).expect("serializes"),
        serde_json::json!({
            "push": true,
            "inbox": false,
            "task": "T7",
            "kind": "note",
            "warnings": ["late"],
            "already": false,
        })
    );
}

#[test]
fn status_carries_the_specs_shape() {
    use team_api::wire::{
        EffectsStatus, Fenced, LeaseAnchor, LedgerStatus, ReplayStatus, ScheduleStatus, Status,
        Unextended,
    };
    let status = Status {
        serving: true,
        fenced: Some(Fenced {
            since: "2026-12-01T09:00:00Z".to_owned(),
        }),
        ledger: LedgerStatus {
            lines: 12,
            chain_head: Some("abc".to_owned()),
        },
        replay: ReplayStatus {
            total: 12,
            bad: 0,
            versions: [("1".to_owned(), 12)].into_iter().collect(),
            breaks: 1,
            unreadable: 2,
        },
        effects: EffectsStatus { standing: 2 },
        schedule: ScheduleStatus {
            last_run: None,
            last_exit: None,
        },
        started_at: "2026-12-02T10:00:00Z".to_owned(),
        unextended: Some(Unextended {
            anchor: LeaseAnchor {
                lines: 14,
                head: "def".to_owned(),
            },
            ledger: LeaseAnchor {
                lines: 12,
                head: "abc".to_owned(),
            },
        }),
    };
    assert_eq!(
        serde_json::to_value(&status).expect("serializes"),
        serde_json::json!({
            "serving": true,
            "fenced": {"since": "2026-12-01T09:00:00Z"},
            "ledger": {"lines": 12, "chain_head": "abc"},
            "replay": {"total": 12, "bad": 0, "versions": {"1": 12}, "breaks": 1, "unreadable": 2},
            "effects": {"standing": 2},
            "schedule": {"last_run": null, "last_exit": null},
            "started_at": "2026-12-02T10:00:00Z",
            "unextended": {
                "anchor": {"lines": 14, "head": "def"},
                "ledger": {"lines": 12, "head": "abc"},
            },
        })
    );
}

#[test]
fn a_status_without_the_replays_break_and_unreadable_counts_reads_them_as_0() {
    let answer = serde_json::json!({
        "serving": true,
        "fenced": null,
        "ledger": {"lines": 3, "chain_head": "abc"},
        "replay": {"total": 3, "bad": 1, "versions": {"1": 3}},
        "effects": {"standing": 0},
        "schedule": {"last_run": null, "last_exit": null},
        "started_at": "2026-12-02T10:00:00Z",
    });

    let status: team_api::wire::Status = serde_json::from_value(answer).expect("an older answer");

    assert_eq!((status.replay.breaks, status.replay.unreadable), (0, 0));
    assert_eq!(status.replay.bad, 1);
}

#[test]
fn a_lease_status_without_the_unchanged_minutes_of_this_machine_reads_them_as_none() {
    let older = serde_json::json!({
        "holder": "box-1", "epoch": 3, "state": "held",
        "taken_at": "2026-12-01T09:00:00Z", "renewed_at": "2026-12-01T09:30:00Z",
        "ttl_minutes": 60, "stolen_from": null, "anchor": null,
        "stale": false, "age_minutes": 5, "mine": false, "lost": false,
        "fenced": null, "offline_since": null, "confirmed": true, "fenced_now": null,
    });
    let status: LeaseStatus = serde_json::from_value(older).expect("an older teamd's answer");
    assert_eq!(
        (status.age_minutes, status.unchanged_minutes),
        (Some(5), None)
    );
}

#[test]
fn an_older_teamds_queue_carries_no_audits_and_no_time_an_item_moved() {
    let older = serde_json::json!({
        "items": [{
            "proposal": "a-item", "kind": "work", "state": "approved", "readiness": "ready",
            "body": "sha256:0", "project": "proj", "summary": "do it", "priority": 2,
            "size": "S", "after": [], "from": [], "takes": [], "alone": false, "citing": [],
            "unblocks": 0, "reasons": [], "problems": [],
        }],
        "left": [], "problems": [], "text": "",
    });
    let answer: team_api::wire::QueueAnswer =
        serde_json::from_value(older).expect("an older teamd's answer");
    assert_eq!(answer.audits, []);
    assert_eq!(answer.items[0].moved, None);
}

#[test]
fn sessions_carries_the_specs_shape() {
    use team_api::wire::{
        Activity, CallLimit, Life, NamedSession, Running, SessionRow, SessionsAnswer,
    };
    use team_model::session::{SessionActivity, SessionLife};
    let answer = SessionsAnswer {
        sessions: vec![SessionRow {
            task: "T7".to_owned(),
            name: "T7-builder-01".to_owned(),
            session: "aaaa1111".to_owned(),
            role: "builder".to_owned(),
            ticket: Some("01".to_owned()),
            worktree: "/w/aaaa1111".to_owned(),
            life: SessionLife::Resumed.into(),
            activity: SessionActivity::WaitingOnPermission.into(),
            quiet: Some(40),
            running: Some(vec![Running {
                tool: "Bash".to_owned(),
                command: Some("team-ci-run agent-team".to_owned()),
                limit: Some(CallLimit::CiRun),
                background: true,
                since: "2026-12-04T10:00:00Z".to_owned(),
                seconds: 40,
                subagent: false,
            }]),
        }],
        coordinator: NamedSession {
            name: "coordinator".to_owned(),
            session: Some("cccc3333".to_owned()),
            activity: SessionActivity::Idle.into(),
            quiet: Some(5),
            running: None,
        },
        assistant: NamedSession {
            name: "assistant".to_owned(),
            session: None,
            activity: Activity::Gone,
            quiet: None,
            running: None,
        },
    };
    let value = serde_json::to_value(&answer).expect("serializes");
    assert_eq!(
        value,
        serde_json::json!({
            "sessions": [{
                "task": "T7",
                "name": "T7-builder-01",
                "session": "aaaa1111",
                "role": "builder",
                "ticket": "01",
                "worktree": "/w/aaaa1111",
                "life": "resumed",
                "activity": "waiting-on-permission",
                "quiet": 40,
                "running": [{
                    "tool": "Bash",
                    "command": "team-ci-run agent-team",
                    "limit": "ci_run",
                    "background": true,
                    "since": "2026-12-04T10:00:00Z",
                    "seconds": 40,
                    "subagent": false,
                }],
            }],
            "coordinator": {"name": "coordinator", "session": "cccc3333", "activity": "idle", "quiet": 5, "running": null},
            "assistant": {"name": "assistant", "session": null, "activity": "gone", "quiet": null, "running": null},
        })
    );
    assert_eq!(
        serde_json::from_value::<SessionsAnswer>(value).expect("reads back"),
        answer
    );
    for life in SessionLife::ALL {
        assert_eq!(
            serde_json::to_value(Life::from(*life)).expect("serializes"),
            serde_json::json!(life.name())
        );
        assert_eq!(SessionLife::from(Life::from(*life)), *life);
    }
    for activity in SessionActivity::ALL {
        assert_eq!(
            serde_json::to_value(Activity::from(*activity)).expect("serializes"),
            serde_json::json!(activity.name())
        );
        assert_eq!(SessionActivity::from(Activity::from(*activity)), *activity);
    }
    assert_eq!(
        [
            CallLimit::Interview,
            CallLimit::CiRun,
            CallLimit::Gate,
            CallLimit::CiWait
        ]
        .map(|limit| serde_json::to_value(limit).expect("serializes")),
        [
            serde_json::json!("interview"),
            serde_json::json!("ci_run"),
            serde_json::json!("gate"),
            serde_json::json!("ci_wait")
        ]
    );
}

#[test]
fn an_uptake_query_names_its_tool_and_takes_optional_bounds() {
    let read: team_api::wire::UptakeQuery =
        serde_json::from_value(serde_json::json!({"tool": "codegraph"})).expect("parses");
    assert_eq!(
        read,
        team_api::wire::UptakeQuery {
            tool: team_api::wire::UptakeTool::Codegraph,
            project: None,
            since: None,
            until: None,
            split: None,
        }
    );
    assert!(
        serde_json::from_value::<team_api::wire::UptakeQuery>(
            serde_json::json!({"tool": "serena"})
        )
        .is_err()
    );
}

fn reference(id: &str) -> DoorRef {
    DoorRef::discord(id).expect("a Discord id")
}

fn each_kind_of_job() -> Vec<DoorJob> {
    let job = |work: DoorWork| DoorJob {
        id: "job-1".to_owned(),
        work,
        deadline: "2026-12-07T10:00:30.000Z".to_owned(),
    };
    vec![
        job(DoorWork::ReadSource(ReadSourceJob {
            message: reference("1001"),
            places: vec![
                DoorPlace::Channel(DoorChannel::Coordinator),
                DoorPlace::Conversation(reference("1002")),
            ],
            since: Some(reference("1000")),
        })),
        job(DoorWork::Post(PostJob {
            place: DoorPlace::Conversation(reference("1002")),
            text: "hello".to_owned(),
            attachments: vec![DoorAttachment {
                path: PathBuf::from("/staged/a.png"),
                name: "a.png".to_owned(),
            }],
            mentions: DoorMentions::None,
            mention_owner: true,
            flags: 4096,
            followed_by: Vec::new(),
        })),
        job(DoorWork::Edit(EditJob {
            message: reference("1001"),
            place: DoorPlace::Channel(DoorChannel::Topic),
            text: "edited".to_owned(),
            mentions: DoorMentions::Users,
        })),
        job(DoorWork::Retract(RetractJob {
            message: reference("1001"),
            place: DoorPlace::Channel(DoorChannel::Assistant),
        })),
        job(DoorWork::ConversationOpen(ConversationOpenJob {
            parent: DoorChannel::Interview,
            name: "T1 interview".to_owned(),
            from_message: Some(reference("1001")),
        })),
        job(DoorWork::ConversationArchive(ConversationArchiveJob {
            conversation: reference("1003"),
        })),
    ]
}

const EACH_KIND_OF_JOB: [&str; 6] = [
    r###"{"id":"job-1","kind":"read-source","message":{"door":"discord","id":"1001"},"places":["coordinator",{"door":"discord","id":"1002"}],"since":{"door":"discord","id":"1000"},"deadline":"2026-12-07T10:00:30.000Z"}"###,
    r###"{"id":"job-1","kind":"post","place":{"door":"discord","id":"1002"},"text":"hello","attachments":[{"path":"/staged/a.png","name":"a.png"}],"mentions":"none","mention_owner":true,"flags":4096,"deadline":"2026-12-07T10:00:30.000Z"}"###,
    r###"{"id":"job-1","kind":"edit","message":{"door":"discord","id":"1001"},"place":"topic","text":"edited","mentions":"users","deadline":"2026-12-07T10:00:30.000Z"}"###,
    r###"{"id":"job-1","kind":"retract","message":{"door":"discord","id":"1001"},"place":"assistant","deadline":"2026-12-07T10:00:30.000Z"}"###,
    r###"{"id":"job-1","kind":"conversation-open","parent":"interview","name":"T1 interview","from_message":{"door":"discord","id":"1001"},"deadline":"2026-12-07T10:00:30.000Z"}"###,
    r###"{"id":"job-1","kind":"conversation-archive","conversation":{"door":"discord","id":"1003"},"deadline":"2026-12-07T10:00:30.000Z"}"###,
];

#[test]
fn a_job_frame_of_each_kind_is_the_json_of_the_untyped_jobs_and_reads_back() {
    for (job, wire) in each_kind_of_job().into_iter().zip(EACH_KIND_OF_JOB) {
        let frame = StreamFrame::Job { data: job.clone() }
            .to_sse()
            .expect("the frame is written");
        assert_eq!(frame, format!("event: job\ndata: {wire}\n\n"));
        assert_eq!(
            StreamFrame::from_sse(&frame),
            Some(Ok(StreamFrame::Job { data: job }))
        );
    }
}

#[test]
fn a_post_jobs_flags_read_back_as_a_number_through_the_tagged_job() {
    let Some(Ok(StreamFrame::Job { data })) =
        StreamFrame::from_sse(&format!("event: job\ndata: {}\n\n", EACH_KIND_OF_JOB[1]))
    else {
        panic!("the post job does not read");
    };
    let DoorWork::Post(post) = data.work else {
        panic!("the post job reads as another kind");
    };
    assert_eq!(post.flags, 4096);
}

fn answer(answer: &impl serde::Serialize) -> String {
    serde_json::to_string(&door::result(answer)).expect("its JSON")
}

#[test]
fn each_type_of_answer_is_the_json_the_door_gave_before_the_answers_were_typed() {
    let found = SourceAnswer::Found {
        from_owner: true,
        author: "757".to_owned(),
        place: FoundPlace {
            conversation: reference("1002"),
            role: PlaceRole::Coordinator,
        },
        created: "2026-12-07T10:00:00Z".to_owned(),
        since: Some("2026-12-07T09:59:00Z".to_owned()),
        edited: false,
        content: "yes".to_owned(),
    };
    let posted = PostAnswer {
        messages: vec![reference("2001")],
        attachments: vec![PostedAttachment {
            message: reference("2001"),
            name: "a.png".to_owned(),
        }],
        failure: Some(DoorFailure::new(DoorFailureClass::Unavailable, "cut")),
        sectioned: false,
    };
    let given = [
        answer(&found),
        answer(&SourceAnswer::NotFound),
        answer(&SourceAnswer::Unreachable {
            reason: "gone".to_owned(),
        }),
        answer(&posted),
        answer(&DoneAnswer {
            failure: Some(DoorFailure::new(
                DoorFailureClass::NotFound,
                "no such message",
            )),
        }),
        answer(&DoneAnswer::default()),
        answer(&ConversationOpenAnswer {
            conversation: Some(reference("1003")),
            failure: None,
        }),
        answer(&ConversationArchiveAnswer {
            already: true,
            failure: None,
        }),
        serde_json::to_string(&door::failed(&DoorFailure::new(DoorFailureClass::Bug, "x")))
            .expect("its JSON"),
    ];
    assert_eq!(
        given,
        [
            r###"{"read":"found","from_owner":true,"author":"757","place":{"conversation":{"door":"discord","id":"1002"},"role":"coordinator"},"created":"2026-12-07T10:00:00Z","since":"2026-12-07T09:59:00Z","edited":false,"content":"yes"}"###,
            r###"{"read":"not-found"}"###,
            r###"{"read":"unreachable","reason":"gone"}"###,
            r###"{"messages":[{"door":"discord","id":"2001"}],"attachments":[{"message":{"door":"discord","id":"2001"},"name":"a.png"}],"failure":{"class":"unavailable","reason":"cut"}}"###,
            r###"{"failure":{"class":"not-found","reason":"no such message"}}"###,
            r###"{}"###,
            r###"{"conversation":{"door":"discord","id":"1003"}}"###,
            r###"{"already":true}"###,
            r###"{"failure":{"class":"bug","reason":"x"}}"###,
        ]
    );
}

fn unread(data: &str) -> Option<Result<StreamFrame, FrameFault>> {
    StreamFrame::from_sse(&format!("event: job\ndata: {data}\n\n"))
}

fn unread_job(reason: &str) -> Option<Result<StreamFrame, FrameFault>> {
    Some(Err(FrameFault::UnreadJob(UnreadJob {
        id: "j".to_owned(),
        reason: reason.to_owned(),
    })))
}

#[test]
fn a_job_frame_whose_id_reads_and_whose_fields_do_not_fit_is_an_unread_job_with_its_reason() {
    let deadline = r#""deadline":"2026-12-07T10:00:30.000Z""#;
    assert_eq!(
        unread(&format!(r#"{{"id":"j",{deadline}}}"#)),
        unread_job("door job j names no kind")
    );
    assert_eq!(
        unread(&format!(r#"{{"id":"j","kind":"wave",{deadline}}}"#)),
        unread_job(r#"door job j's kind "wave" is not one this door knows"#)
    );
    assert_eq!(
        unread(r#"{"id":"j","kind":"retract","message":"1001","place":"topic"}"#),
        unread_job("door job j gives no deadline")
    );
    assert_eq!(
        unread(&format!(
            r#"{{"id":"j","kind":"post","text":"hello",{deadline}}}"#
        )),
        unread_job("door job j's fields are not a post job's: missing field `place`")
    );
    assert_eq!(
        unread(&format!(
            r#"{{"id":"j","kind":"retract","message":"1001","place":true,{deadline}}}"#
        )),
        unread_job(
            "door job j's fields are not a retract job's: data did not match any variant of untagged enum DoorPlace"
        )
    );
}

#[test]
fn a_job_frame_with_no_id_or_no_object_breaks_the_stream_as_before() {
    for (data, problem) in [
        (
            r#"{"kind":"post"}"#,
            "a job frame's data is not a door job: it has no id",
        ),
        (
            r#"{"id":7,"kind":"post"}"#,
            "a job frame's data is not a door job: its id 7 is not a string",
        ),
        (
            "[1]",
            "a job frame's data is not a door job: [1] is not an object",
        ),
    ] {
        assert_eq!(
            unread(data),
            Some(Err(FrameFault::Unreadable(problem.to_owned()))),
            "{data}"
        );
    }
    let Some(Err(FrameFault::Unreadable(problem))) = unread("{") else {
        panic!("a job frame that is not JSON reads");
    };
    assert!(
        problem.starts_with("a job frame's data is not a door job: EOF"),
        "{problem}"
    );
}

#[test]
fn a_door_jobs_kind_and_answer_are_named_by_its_type_alone() {
    fn kind_of<J: DoorJobType>(_: &J, _: Option<J::Answer>) -> DoorJobKind {
        J::KIND
    }
    let read: Option<SourceAnswer> = None;
    let posted: Option<PostAnswer> = None;
    let done: Option<DoneAnswer> = None;
    let opened: Option<ConversationOpenAnswer> = None;
    let archived: Option<ConversationArchiveAnswer> = None;
    let kinds: Vec<DoorJobKind> = each_kind_of_job()
        .into_iter()
        .map(|job| match job.work {
            DoorWork::ReadSource(job) => kind_of(&job, read.clone()),
            DoorWork::Post(job) => kind_of(&job, posted.clone()),
            DoorWork::Edit(job) => kind_of(&job, done.clone()),
            DoorWork::Retract(job) => kind_of(&job, done.clone()),
            DoorWork::ConversationOpen(job) => kind_of(&job, opened.clone()),
            DoorWork::ConversationArchive(job) => kind_of(&job, archived.clone()),
        })
        .collect();
    assert_eq!(
        kinds,
        each_kind_of_job()
            .iter()
            .map(DoorJob::kind)
            .collect::<Vec<_>>()
    );
}

#[test]
fn an_uptake_answer_carries_the_specs_keys() {
    let answer = team_api::wire::UptakeAnswer {
        groups: vec![team_api::wire::UptakeGroup {
            role: "builder".to_owned(),
            period: team_api::wire::UptakePeriod::After,
            arm: team_api::wire::UptakeArm::Without,
            sessions: 3,
            read: 2,
            missing: 1,
            using: 1,
            share: Some("50.0".to_owned()),
            calls: 4,
            mcp: 3,
            cli: 1,
            calls_per_session: Some("2.00".to_owned()),
            calls_per_using: Some("4.00".to_owned()),
            first: Some(team_api::wire::UptakeSpread {
                median: 2,
                min: 2,
                max: 2,
            }),
            after_search: 1,
            searches_per_session: Some("0.50".to_owned()),
            reads_per_session: None,
            end_context: Some(1200),
            subagent_calls: 0,
        }],
        stop_rule: team_api::wire::UptakeStopRule {
            read: 2,
            using: 1,
            share: Some("50.0".to_owned()),
            under_a_third: false,
        },
    };
    let value = serde_json::to_value(&answer).expect("serializes");
    assert_eq!(value["groups"][0]["period"], "after");
    assert_eq!(value["groups"][0]["arm"], "-");
    assert_eq!(value["groups"][0]["first"]["median"], 2);
    assert_eq!(
        value["groups"][0]["reads_per_session"],
        serde_json::Value::Null
    );
    assert_eq!(
        value["stop_rule"],
        serde_json::json!({"read": 2, "using": 1, "share": "50.0", "under_a_third": false})
    );
    assert_eq!(
        serde_json::from_value::<team_api::wire::UptakeAnswer>(value).expect("reads back"),
        answer
    );
}

#[test]
fn a_ledger_frame_carries_its_line_number_as_its_id_and_reads_back() {
    let line = serde_json::json!({"v": 2, "task": "T1", "event": "ran", "exit": 0});
    let frame = StreamFrame::Ledger {
        id: 7,
        data: line.clone(),
    };
    let text = frame.to_sse().expect("the frame is written");
    assert_eq!(
        text,
        "event: ledger\nid: 7\ndata: {\"v\":2,\"task\":\"T1\",\"event\":\"ran\",\"exit\":0}\n\n"
    );
    assert_eq!(StreamFrame::from_sse(&text), Some(Ok(frame)));
}

#[test]
fn a_comment_alone_is_no_frame_and_a_broken_frame_says_what_is_wrong() {
    assert_eq!(StreamFrame::from_sse(": keep-alive\n\n"), None);
    assert_eq!(
        StreamFrame::from_sse("event: ledger\nid: seven\ndata: {}\n\n"),
        Some(Err(FrameFault::Unreadable(
            "a ledger frame's id Some(\"seven\") is not a line number".to_owned()
        )))
    );
    assert_eq!(
        StreamFrame::from_sse("event: tick\ndata: {}\n\n"),
        Some(Err(FrameFault::Unreadable(
            "the stream sent an unknown event \"tick\"".to_owned()
        )))
    );
}

#[test]
fn each_door_job_kind_has_the_specs_wire_name() {
    for (kind, name) in [
        (DoorJobKind::ReadSource, "read-source"),
        (DoorJobKind::Post, "post"),
        (DoorJobKind::Edit, "edit"),
        (DoorJobKind::Retract, "retract"),
        (DoorJobKind::ConversationOpen, "conversation-open"),
        (DoorJobKind::ConversationArchive, "conversation-archive"),
    ] {
        assert_eq!(kind.name(), name);
        assert_eq!(
            serde_json::to_value(kind).expect("a name"),
            serde_json::Value::from(name)
        );
    }
}

#[test]
fn a_memory_due_query_reads_back_as_it_was_sent() {
    let named = MemoryDueQuery {
        projects: vec!["agent-team".to_owned(), "a_b.c".to_owned()],
        list: true,
        limit: Some(5),
    };
    assert_eq!(
        named.to_query(),
        "?project=agent-team&project=a_b.c&list=true&limit=5"
    );
    let sent = named.to_query();
    assert_eq!(MemoryDueQuery::parse(sent.strip_prefix('?')), Ok(named));
    assert_eq!(MemoryDueQuery::default().to_query(), "");
    assert_eq!(MemoryDueQuery::parse(None), Ok(MemoryDueQuery::default()));
}

#[test]
fn a_memory_due_query_of_another_shape_is_refused_naming_it() {
    for pair in [
        "project=",
        "project=a/b",
        "project=a%20b",
        "list=1",
        "limit=-1",
        "limit=",
        "task=T1",
        "list",
    ] {
        assert_eq!(
            MemoryDueQuery::parse(Some(pair)),
            Err(format!(
                "memory due takes only project=, list=true and limit= with a plain value, not {pair}"
            ))
        );
    }
}

#[test]
fn a_findings_look_query_reads_back_as_it_was_sent_and_another_shape_is_refused() {
    for list in [false, true] {
        let asked = FindingsLookQuery {
            project: "a_b.c".to_owned(),
            list,
        };
        let sent = asked.to_query();
        assert_eq!(FindingsLookQuery::parse(sent.strip_prefix('?')), Ok(asked));
    }
    for query in [
        None,
        Some("project="),
        Some("project=a/b"),
        Some("project=a&list=1"),
        Some("list=true"),
        Some("project=a&task=T1"),
    ] {
        let refused = FindingsLookQuery::parse(query).expect_err("another shape");
        assert_eq!(refused, FindingsLookQueryError::NotAProjectAndList);
        assert_eq!(
            refused.to_string(),
            "findings look takes a project= and list=true and no more"
        );
    }
}
