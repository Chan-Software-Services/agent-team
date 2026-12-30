#![cfg(test)]

mod home;

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, ClientError};
use team_api::wire::{
    ConversationArchiveRequest, ConversationKind, ConversationOpenRequest, DoorJob, DoorJobKind,
    LeaseAnchorRequest, LeaseReleaseRequest, LeaseSteal, LeaseTakeRequest, PostAnswer, PostRequest,
    PostTo,
};
use team_clock::SystemClock;
use team_core::lease::Ports;
use team_harness::fake::FakeHarness;
use team_model::error::Class;
use team_model::lease::{LOCK, Lease, LocalLease, PROBE, Probe, RECORD, State};
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use teamd::lease::LeasePorts;
use vcs_github::gh::{GitHub, Settings};

use home::{Engine, Home, door_job, lease_on_origin, now, push_lease};

const SESSION_ID: &str = "aaaa1111-0000-4000-8000-000000000000";
const RECORDED_WORKTREE: &str = "/home/someone/work/T1";

fn launched(role: &str) -> Home {
    built(Some(role))
}

fn coordinator() -> Home {
    built(None)
}

fn built(launched: Option<&str>) -> Home {
    let home = Home::new();
    home.released();
    fs::create_dir_all(home.worktree().join(".scratch/task")).expect("the task directory");
    scannable(&home);
    let mut lines = vec![
        json!({"ts": "2026-12-07T10:00:00Z", "task": "T1", "event": "opened", "project": "proj",
            "path": "feature", "type": "feat", "title": "X", "branch": "feat/T1-x", "base": "dev",
            "base_sha": "0123456", "worktree": RECORDED_WORKTREE}),
        json!({"ts": "2026-12-07T10:00:01Z", "task": "T1", "event": "conversation",
            "conversation": {"door": "discord", "id": "500"}}),
        json!({"ts": "2026-12-07T10:00:02Z", "task": "T1", "event": "interview-conversation",
            "conversation": {"door": "discord", "id": "501"}}),
        json!({"ts": "2026-12-07T10:00:03Z", "task": "T2", "event": "interview-conversation",
            "conversation": {"door": "discord", "id": "502"}}),
    ];
    if let Some(role) = launched {
        lines.push(
            json!({"ts": "2026-12-07T10:00:04Z", "task": "T1", "event": "launch", "role": role,
            "session": "aaaa1111", "toolkits": [], "worktree": RECORDED_WORKTREE}),
        );
    }
    let ledger = lines
        .iter()
        .map(|line| format!("{line}\n"))
        .collect::<String>();
    home.write_ledger(&ledger);
    stub_claude(&home);
    home
}

fn scannable(home: &Home) {
    fs::create_dir_all(home.records().join("projects/proj")).expect("the team home");
    fs::write(
        home.records().join("projects.toml"),
        concat!(
            "[proj]\n",
            "repo = \"owner/proj\"\n",
            "path = \"projects/proj\"\n",
            "base = \"dev\"\n",
            "delivery = \"direct-pr\"\n",
            "merge_method = \"merge\"\n",
            "required_checks = []\n",
            "task_dir = \".scratch/task\"\n",
            "docs = []\n",
            "toolkits = []\n",
            "pool = { provider = \"git\", slots = [\"slots/proj/1\"] }\n",
        ),
    )
    .expect("the registry");
    fs::write(
        home.records().join("projects/proj/real-data-markers.json"),
        r#"{"schema": "team-real-data-markers/1", "markers": []}"#,
    )
    .expect("its markers");
}

fn stub_claude(home: &Home) {
    let list = json!([
        {"id": "aaaa1111", "name": "T1-worker", "state": "working", "sessionId": SESSION_ID,
            "pid": std::process::id()},
    ]);
    home.stub("claude", &format!("#!/bin/sh\nprintf '%s\\n' '{list}'\n"));
}

fn unlistable_sessions(home: &Home) {
    home.stub("claude", "#!/bin/sh\nexit 3\n");
}

impl Home {
    fn worktree(&self) -> PathBuf {
        self.root().join("home/work/T1")
    }

    fn released_by(&self, machine: &str, commit: &str, probed: Probe) {
        let record = LocalLease {
            commit: commit.to_owned(),
            holder: Some(machine.to_owned()),
            epoch: 1,
            state: State::Released,
            taken_at: None,
            written_at: "2026-12-07T10:00:00Z".to_owned(),
        };
        let lock = fs::File::options()
            .write(true)
            .create(true)
            .truncate(false)
            .open(self.state().join(LOCK))
            .expect("the lease's lock opens");
        lock.lock().expect("the lease's lock");
        fs::write(
            self.state().join(RECORD),
            serde_json::to_vec(&record).expect("the record's bytes"),
        )
        .expect("the record");
        fs::write(
            self.state().join(PROBE),
            serde_json::to_vec(&probed).expect("the probe's bytes"),
        )
        .expect("the probe");
    }

    fn probe_of(&self, tip: &str, lease: Lease) -> Probe {
        Probe {
            checked_at: now(),
            reachable: true,
            tip: Some(tip.to_owned()),
            lease: Some(lease),
            unchanged_seconds: 0,
        }
    }

    fn probed(&self) -> Probe {
        let path = self.state().join(PROBE);
        serde_json::from_slice(&fs::read(path).expect("the probe")).expect("a probe")
    }

    fn task_file(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let path = self.worktree().join(".scratch/task").join(name);
        fs::write(&path, bytes).expect("the task's file");
        path
    }
}

struct LeaseOverGit {
    platform: Arc<FakePlatform>,
    github: GitHub,
    harness: FakeHarness,
}

impl LeasePorts for LeaseOverGit {
    fn ports(&self) -> Ports<'_> {
        Ports {
            platform: self.platform.as_ref(),
            vcs: &self.github,
            clock: &SystemClock,
            harness: &self.harness,
        }
    }
}

fn engine_reading_the_lease(home: &Home) -> Engine {
    let platform = Arc::clone(home.platform());
    let user = home.root().join("home");
    let code = home.code();
    home.serve_with(&[], |parts| {
        parts.code = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
        parts.lease = Arc::new(move || {
            Ok(Box::new(LeaseOverGit {
                github: GitHub::new(&Settings::new(&user, &code), platform.clone())?,
                harness: FakeHarness::with_sessions(Vec::new()),
                platform: Arc::clone(&platform),
            }) as Box<dyn LeasePorts>)
        });
    })
}

fn request(to: PostTo, task: Option<&str>, file: &Path, attach: Vec<PathBuf>) -> PostRequest {
    PostRequest {
        to,
        task: task.map(str::to_owned),
        file: Some(file.to_path_buf()),
        attach,
        retract: None,
        call: None,
        thread: None,
        release: false,
    }
}

fn release_line(file: &Path, thread: Option<&str>) -> PostRequest {
    PostRequest {
        thread: thread.map(str::to_owned),
        release: true,
        ..request(PostTo::Assistant, None, file, Vec::new())
    }
}

fn in_thread(
    home: &Home,
    runtime: PathBuf,
    request: PostRequest,
) -> thread::JoinHandle<Result<PostAnswer, ClientError>> {
    let records = home.records();
    thread::spawn(move || Client::connect(&runtime, &records)?.post(&request))
}

fn answer(door: &Client, job: &DoorJob, result: &Value) {
    door.door_result(&job.id, &home::answer(result))
        .expect("the result is taken");
}

fn assert_refused(error: &ClientError, words: &str) {
    assert_eq!(
        (error.class(), error.to_string()),
        (Class::Refused, words.to_owned())
    );
}

#[test]
fn a_planners_post_from_its_launchs_process_tree_goes_only_to_its_own_interview_conversation() {
    let home = launched("planner");
    let question = home.task_file("q.md", b"Which of the two stays?\n");
    let image = home.task_file("shot.png", b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR");
    let program = home.program();
    let service = program.serve();
    let client = program.client();
    let (door, mut jobs) = program.door();

    let caller = in_thread(
        &home,
        program.runtime(),
        request(
            PostTo::Interview,
            Some("T1"),
            &question,
            vec![image.clone()],
        ),
    );
    let job = door_job(&door, &mut jobs);
    assert_eq!(job.kind(), DoorJobKind::Post);
    assert_eq!(
        job.work.fields().expect("its fields")["place"],
        json!({"door": "discord", "id": "501"})
    );
    assert_eq!(
        job.work.fields().expect("its fields")["text"],
        json!("Which of the two stays?")
    );
    answer(
        &door,
        &job,
        &json!({
            "messages": [{"door": "discord", "id": "601"}],
            "attachments": [{"message": {"door": "discord", "id": "601"}, "name": "shot.png"}],
        }),
    );
    let posted = caller.join().expect("the caller ends").expect("the post");
    assert_eq!(posted.messages, ["601"]);
    let images = home.events("attachment-posted");
    assert_eq!(images.len(), 1, "{}", home.text());
    assert_eq!(images[0]["conversation_kind"], json!("interview"));

    let retracting = in_thread(
        &home,
        program.runtime(),
        PostRequest {
            file: None,
            retract: Some("601".to_owned()),
            call: None,
            ..request(PostTo::Interview, Some("T1"), &question, Vec::new())
        },
    );
    let job = door_job(&door, &mut jobs);
    assert_eq!(job.kind(), DoorJobKind::Retract);
    answer(&door, &job, &json!({}));
    let retracted = retracting
        .join()
        .expect("the caller ends")
        .expect("the retract");
    assert_eq!(retracted.retracted.as_deref(), Some("601"));
    assert_eq!(home.events("attachment-retracted").len(), 1);

    let before = home.text();
    let words = "a planner posts only to its own task's interview conversation";
    for (to, task) in [
        (PostTo::Task, Some("T1")),
        (PostTo::Interview, Some("T2")),
        (PostTo::Coordinator, None),
        (PostTo::Assistant, None),
    ] {
        let refused = client
            .post(&request(to, task, &question, Vec::new()))
            .expect_err("a post outside its own interview conversation");
        assert_refused(&refused, words);
    }
    let elsewhere = home.root().join("q.md");
    fs::write(&elsewhere, "Which of the two stays?\n").expect("a file outside");
    let outside = client
        .post(&request(
            PostTo::Interview,
            Some("T1"),
            &elsewhere,
            Vec::new(),
        ))
        .expect_err("a file outside the task directory");
    assert_refused(
        &outside,
        &format!(
            "cannot post {}: a worker session posts only a file in T1's task directory",
            elsewhere.display()
        ),
    );
    assert_eq!(home.text(), before, "a refused post logged a line");
    assert_eq!(service.stop().code(), Some(0));
}

#[test]
fn a_builders_post_from_its_launchs_process_tree_is_refused_even_to_its_tasks_interview() {
    let home = launched("builder");
    let question = home.task_file("q.md", b"Which of the two stays?\n");
    let program = home.program();
    let service = program.serve();
    let client = program.client();
    let before = home.text();
    for to in [PostTo::Interview, PostTo::Task] {
        let refused = client
            .post(&request(to, Some("T1"), &question, Vec::new()))
            .expect_err("a builder's post");
        assert_refused(
            &refused,
            "a builder posts only to its own task's interview conversation",
        );
    }
    let retract = client
        .post(&PostRequest {
            file: None,
            retract: Some("601".to_owned()),
            call: None,
            ..request(PostTo::Interview, Some("T1"), &question, Vec::new())
        })
        .expect_err("a builder's retract");
    assert_refused(
        &retract,
        "a builder posts only to its own task's interview conversation",
    );
    assert_eq!(home.text(), before);
    assert_eq!(service.stop().code(), Some(0));
}

#[test]
fn a_builders_conversation_open_or_archive_from_its_launchs_process_tree_is_refused_at_once() {
    let home = launched("builder");
    let program = home.program();
    let service = program.serve();
    let client = program.client();
    let before = home.text();
    let started = Instant::now();
    let opened = client
        .conversation_open(&ConversationOpenRequest {
            kind: ConversationKind::Task,
            task: Some("T1".to_owned()),
            name: "T1 again".to_owned(),
            from: None,
        })
        .expect_err("a builder's open");
    assert_refused(
        &opened,
        "a builder session opens no conversation: that is the coordinator's; send it your message",
    );
    let archived = client
        .conversation_archive(&ConversationArchiveRequest {
            conversation: "1001".to_owned(),
        })
        .expect_err("a builder's archive");
    assert_refused(
        &archived,
        "a builder session archives no conversation: that is the coordinator's; send it your message",
    );
    assert!(
        started.elapsed() < Duration::from_secs(20),
        "a refusal waited on a door job"
    );
    assert_eq!(home.text(), before);
    assert_eq!(service.stop().code(), Some(0));
}

#[test]
fn a_builders_process_moves_the_lease_by_none_of_its_verbs() {
    let home = launched("builder");
    let program = home.program();
    let service = program.serve();
    let client = program.client();
    let before = home.text();
    let forced = LeaseTakeRequest {
        steal: Some(LeaseSteal::default()),
        accept_ledger: None,
    };
    for (verb, answer) in [
        ("take", client.lease_take(&LeaseTakeRequest::default())),
        ("take", client.lease_take(&forced)),
        ("renew", client.lease_renew()),
        (
            "release",
            client.lease_release(&LeaseReleaseRequest::default()),
        ),
        (
            "anchor",
            client.lease_anchor(&LeaseAnchorRequest {
                commit: "0123456".to_owned(),
            }),
        ),
    ] {
        assert_refused(
            &answer.expect_err("a builder's lease command"),
            &format!(
                "a builder session runs no team lease {verb}: that is the coordinator's; send it your message"
            ),
        );
    }
    assert_eq!(home.text(), before);
    assert_eq!(service.stop().code(), Some(0));
}

#[test]
fn a_lease_command_is_refused_while_the_session_list_cannot_be_read() {
    let home = launched("builder");
    unlistable_sessions(&home);
    let program = home.program();
    let service = program.serve();
    let client = program.client();
    let before = home.text();
    let refused = client.lease_renew().expect_err("a renew by who knows whom");
    assert_eq!(
        (refused.class(), refused.reason_id()),
        (Class::Unavailable, "command_failed"),
        "{refused}"
    );
    assert_eq!(home.text(), before);
    assert_eq!(service.stop().code(), Some(0));
}

#[test]
fn a_release_line_is_posted_in_its_thread_by_the_machine_that_just_released_and_logs_nothing() {
    let home = coordinator();
    home.released_by("box-1", "abc1234", {
        home.probe_of("abc1234", Lease::released())
    });
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let engine = engine_reading_the_lease(&home);
    let (door, mut jobs) = engine.door();
    let before = home.text();

    let caller = in_thread(
        &home,
        home.platform().runtime_dir(),
        release_line(&line, Some("777")),
    );
    let job = door_job(&door, &mut jobs);
    assert_eq!(job.kind(), DoorJobKind::Post);
    let fields = job.work.fields().expect("its fields");
    assert_eq!(fields["place"], json!({"door": "discord", "id": "777"}));
    assert_eq!(fields["text"], json!("Released at 10:00 from box-1."));
    answer(
        &door,
        &job,
        &json!({"messages": [{"door": "discord", "id": "801"}]}),
    );
    let posted = caller.join().expect("the caller ends").expect("the post");
    assert_eq!(posted.messages, ["801"]);

    let caller = in_thread(
        &home,
        home.platform().runtime_dir(),
        release_line(&line, None),
    );
    let job = door_job(&door, &mut jobs);
    assert_eq!(
        job.work.fields().expect("its fields")["place"],
        json!("assistant")
    );
    answer(
        &door,
        &job,
        &json!({"messages": [{"door": "discord", "id": "802"}]}),
    );
    assert_eq!(
        caller
            .join()
            .expect("the caller ends")
            .expect("the post")
            .messages,
        ["802"]
    );
    assert_eq!(home.text(), before, "a release line logged a line");
    engine.stop();
}

#[test]
fn a_release_line_is_refused_unless_this_machine_just_released_the_lease_and_no_other_holds_it() {
    let home = coordinator();
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let engine = engine_reading_the_lease(&home);
    let client = engine.client();
    let before = home.text();
    let words = "a release line is posted only by the machine whose lease record says it released the lease";

    let no_record = client
        .post(&release_line(&line, Some("777")))
        .expect_err("a release line with no record");
    assert_refused(&no_record, words);

    home.released_by("box-2", "abc1234", {
        home.probe_of("abc1234", Lease::released())
    });
    let elsewhere = client
        .post(&release_line(&line, Some("777")))
        .expect_err("a release line of another machine's release");
    assert_refused(&elsewhere, words);

    let taken = Lease {
        holder: Some("box-2".to_owned()),
        epoch: 2,
        state: State::Held,
        ..Lease::released()
    };
    home.released_by("box-1", "abc1234", home.probe_of("def5678", taken));
    let lost = client
        .post(&release_line(&line, Some("777")))
        .expect_err("a release line after another machine took the lease");
    assert!(
        lost.to_string().contains("box-2"),
        "the refusal names the new holder: {lost}"
    );

    home.released_by(
        "box-1",
        "abc1234",
        home.probe_of("abc1234", Lease::released()),
    );
    let plain = client
        .post(&request(PostTo::Assistant, None, &line, Vec::new()))
        .expect_err("a plain assistant post after the release");
    assert!(plain.to_string().contains("released the lease"), "{plain}");
    for bad in ["not-a-number", "", "12 34"] {
        let refused = client
            .post(&release_line(&line, Some(bad)))
            .expect_err("a thread that is no Discord id");
        assert_eq!(refused.class(), Class::Refused, "{bad}: {refused}");
    }
    let coordinator = client
        .post(&PostRequest {
            to: PostTo::Coordinator,
            ..release_line(&line, None)
        })
        .expect_err("a release line to #coordinator");
    assert_eq!(coordinator.class(), Class::Refused, "{coordinator}");
    let thread_alone = client
        .post(&PostRequest {
            release: false,
            ..release_line(&line, Some("777"))
        })
        .expect_err("a thread without the release flag");
    assert_eq!(thread_alone.class(), Class::Refused, "{thread_alone}");

    home.task_file(
        "secret.md",
        b"token ghp_abcdefghijklmnopqrstuvwxyz0123456789\n",
    );
    let secret = client
        .post(&release_line(
            &home.worktree().join(".scratch/task/secret.md"),
            Some("777"),
        ))
        .expect_err("a release line the scan refuses");
    assert_eq!(secret.class(), Class::Refused, "{secret}");
    assert_eq!(home.text(), before);
    engine.stop();
}

fn held_by_box_2() -> Lease {
    Lease {
        holder: Some("box-2".to_owned()),
        epoch: 2,
        state: State::Held,
        ..Lease::released()
    }
}

const LOST_TO_BOX_2: &str = "box-1 no longer holds the lease: origin names box-2 (held, epoch 2): a machine that lost the lease posts nothing to Discord; the assistant on the holder answers #assistant.";

#[test]
fn a_release_line_is_refused_when_origin_stops_answering_after_it_named_another_holder() {
    let home = coordinator();
    home.released_by(
        "box-1",
        "abc1234",
        home.probe_of("def5678", held_by_box_2()),
    );
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let engine = engine_reading_the_lease(&home);
    let client = engine.client();
    client.lease_status().expect("the status");
    assert!(
        !home.probed().reachable,
        "teamd read an origin that answers"
    );
    let lost = client
        .post(&release_line(&line, Some("777")))
        .expect_err("a release line after another machine took the lease");
    assert_refused(&lost, LOST_TO_BOX_2);
    engine.stop();
}

#[test]
fn a_release_line_is_refused_once_another_machine_takes_the_lease_after_teamds_last_reading() {
    let home = coordinator();
    let released = Lease {
        holder: Some("box-1".to_owned()),
        epoch: 1,
        ..Lease::released()
    };
    let commit = lease_on_origin(home.root(), &home.records(), &released);
    home.released_by("box-1", &commit, home.probe_of(&commit, released));
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let engine = engine_reading_the_lease(&home);
    let client = engine.client();
    let (door, mut jobs) = engine.door();

    let caller = in_thread(
        &home,
        home.platform().runtime_dir(),
        release_line(&line, Some("777")),
    );
    let job = door_job(&door, &mut jobs);
    answer(
        &door,
        &job,
        &json!({"messages": [{"door": "discord", "id": "801"}]}),
    );
    caller.join().expect("the caller ends").expect("the post");

    push_lease(&home.records(), &held_by_box_2());
    let lost = client
        .post(&release_line(&line, Some("777")))
        .expect_err("a release line after another machine took the lease");
    assert_refused(&lost, LOST_TO_BOX_2);
    engine.stop();
}

#[test]
fn a_workers_release_line_is_refused_even_on_the_machine_that_released() {
    let home = launched("planner");
    home.released_by("box-1", "abc1234", {
        home.probe_of("abc1234", Lease::released())
    });
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let program = home.program();
    let service = program.serve();
    let client = program.client();
    let refused = client
        .post(&release_line(&line, Some("777")))
        .expect_err("a planner's release line");
    assert_refused(
        &refused,
        "a planner posts only to its own task's interview conversation",
    );
    assert_eq!(service.stop().code(), Some(0));
}
