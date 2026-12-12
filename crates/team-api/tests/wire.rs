#![cfg(test)]

use std::path::PathBuf;

use team_api::wire::{
    API_VERSION, DoorJob, DoorJobKind, ErrorBody, ErrorClass, ErrorEnvelope, InboxAnswer,
    LeaseStatus, StreamFrame, exit_code, http_status, socket_path,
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
        let back = Error::from(read);
        assert_eq!(back.class, *class);
        assert_eq!(back.reason.id(), sent.reason.id());
        assert_eq!(back.to_string(), sent.to_string());
        assert_eq!(exit_code(&back), class.exit_code());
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
        .map(|class| exit_code(&one_of(*class)))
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

fn door_job() -> DoorJob {
    let mut fields = serde_json::Map::new();
    fields.insert(
        "message".to_owned(),
        serde_json::json!({"door": "discord", "id": "1001"}),
    );
    fields.insert(
        "places".to_owned(),
        serde_json::json!(["coordinator", u64::MAX]),
    );
    DoorJob {
        id: "job-0a1b2c3d-1".to_owned(),
        kind: DoorJobKind::ReadSource,
        deadline: "2026-12-07T10:00:30Z".to_owned(),
        fields,
    }
}

#[test]
fn a_job_frame_is_the_specs_object_with_its_fields_between_kind_and_deadline() {
    let frame = StreamFrame::Job { data: door_job() }.to_sse();
    assert_eq!(
        frame,
        format!(
            "event: job\ndata: {{\"id\":\"job-0a1b2c3d-1\",\"kind\":\"read-source\",\"message\":{{\"door\":\"discord\",\"id\":\"1001\"}},\"places\":[\"coordinator\",{}],\"deadline\":\"2026-12-07T10:00:30Z\"}}\n\n",
            u64::MAX
        )
    );
    assert_eq!(
        StreamFrame::from_sse(&frame),
        Some(Ok(StreamFrame::Job { data: door_job() }))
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
    let text = frame.to_sse();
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
        Some(Err(
            "a ledger frame's id Some(\"seven\") is not a line number".to_owned()
        ))
    );
    assert_eq!(
        StreamFrame::from_sse("event: tick\ndata: {}\n\n"),
        Some(Err("the stream sent an unknown event \"tick\"".to_owned()))
    );
    let Some(Err(problem)) = StreamFrame::from_sse("event: job\ndata: {\"id\":\"j\"}\n\n") else {
        panic!("a job without its kind is refused");
    };
    assert!(
        problem.starts_with("a job frame's data is not a door job: missing field `kind`"),
        "{problem}"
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
