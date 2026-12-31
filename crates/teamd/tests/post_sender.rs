#![cfg(test)]

mod common;

use std::fs;
use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, ClientError, Events};
use team_api::wire::{
    ConversationArchiveRequest, ConversationKind, ConversationOpenRequest, DoorJob, DoorJobKind,
    DoorJobResult, LeaseAnchorRequest, LeaseReleaseRequest, LeaseSteal, LeaseTakeRequest,
    PostAnswer, PostRequest, PostTo, StreamFrame,
};
use team_clock::{Clock, SystemClock};
use team_model::error::Class;
use team_model::lease::{Lease, LocalLease, PROBE, Probe, RECORD, State};
use tempfile::TempDir;

const START_WAIT: Duration = Duration::from_secs(20);
const END_WAIT: Duration = Duration::from_secs(20);
const SESSION_ID: &str = "aaaa1111-0000-4000-8000-000000000000";
const RECORDED_WORKTREE: &str = "/home/someone/work/T1";

struct Home {
    root: PathBuf,
    worktree: PathBuf,
    _dir: TempDir,
}

impl Home {
    fn launched(role: &str) -> Home {
        Home::built(Some(role))
    }

    fn coordinator() -> Home {
        Home::built(None)
    }

    fn built(launched: Option<&str>) -> Home {
        let dir = common::home();
        let root = dir.path().to_path_buf();
        let worktree = root.join("work/T1");
        fs::create_dir_all(worktree.join(".scratch/task")).expect("the task directory");
        fs::create_dir_all(root.join("records/projects/proj")).expect("the team home");
        fs::create_dir_all(common::xdg_runtime_dir(&root)).expect("the runtime directory");
        let home = Home {
            root,
            worktree,
            _dir: dir,
        };
        home.scannable();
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
        fs::write(home.ledger(), ledger).expect("the ledger");
        home.stub_claude();
        home.watched();
        home
    }

    fn released_by(&self, machine: &str, commit: &str, probed: Probe) {
        let state = self.root.join(".local/state/agent-team");
        let record = LocalLease {
            commit: commit.to_owned(),
            holder: Some(machine.to_owned()),
            epoch: 1,
            state: State::Released,
            taken_at: None,
            written_at: "2026-12-07T10:00:00Z".to_owned(),
        };
        fs::write(
            state.join(RECORD),
            serde_json::to_vec(&record).expect("the record's bytes"),
        )
        .expect("the record");
        fs::write(
            state.join(PROBE),
            serde_json::to_vec(&probed).expect("the probe's bytes"),
        )
        .expect("the probe");
    }

    fn probe_of(&self, tip: &str, lease: Lease) -> Probe {
        Probe {
            checked_at: format!("{:.0}", SystemClock.now()),
            reachable: true,
            tip: Some(tip.to_owned()),
            lease: Some(lease),
            unchanged_seconds: 0,
        }
    }

    fn probed(&self) -> Probe {
        let path = self.root.join(".local/state/agent-team").join(PROBE);
        serde_json::from_slice(&fs::read(path).expect("the probe")).expect("a probe")
    }

    fn watched(&self) {
        let state = self.root.join(".local/state/agent-team");
        fs::create_dir_all(&state).expect("the state directory");
        fs::write(self.root.join(".config/agent-team/machine"), "box-1\n").expect("the machine");
        let probe = Probe {
            checked_at: format!("{:.0}", SystemClock.now()),
            reachable: true,
            tip: None,
            lease: None,
            unchanged_seconds: 0,
        };
        fs::write(
            state.join(PROBE),
            serde_json::to_vec(&probe).expect("the probe's bytes"),
        )
        .expect("the probe");
    }

    fn scannable(&self) {
        let config = self.root.join(".config/agent-team");
        fs::create_dir_all(&config).expect("the config directory");
        let details = config.join("owner-details.json");
        fs::write(
            &details,
            r#"{"schema": "team-owner-details/1", "details": []}"#,
        )
        .expect("the owner's details");
        fs::set_permissions(&details, fs::Permissions::from_mode(0o600)).expect("their mode");
        fs::write(
            self.records().join("projects.toml"),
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
            self.records().join("projects/proj/real-data-markers.json"),
            r#"{"schema": "team-real-data-markers/1", "markers": []}"#,
        )
        .expect("its markers");
    }

    fn stub_claude(&self) {
        let bin = self.bin();
        fs::create_dir_all(&bin).expect("the stub directory");
        let list = json!([
            {"id": "aaaa1111", "name": "T1-worker", "state": "working", "sessionId": SESSION_ID,
                "pid": std::process::id()},
        ]);
        let claude = bin.join("claude");
        fs::write(&claude, format!("#!/bin/sh\nprintf '%s\\n' '{list}'\n")).expect("the stub");
        fs::set_permissions(&claude, fs::Permissions::from_mode(0o755)).expect("its mode");
    }

    fn unlistable_sessions(&self) {
        fs::write(self.bin().join("claude"), "#!/bin/sh\nexit 3\n").expect("the stub");
    }

    fn bin(&self) -> PathBuf {
        self.root.join("bin")
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn ledger(&self) -> PathBuf {
        self.records().join("ledger.jsonl")
    }

    fn text(&self) -> String {
        fs::read_to_string(self.ledger()).unwrap_or_default()
    }

    fn agent_runtime(&self) -> PathBuf {
        common::runtime_dir(&self.root)
    }

    fn command(&self, arguments: &[&str]) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
        command
            .args(arguments)
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .envs(common::team_cli_env())
            .env(
                "PATH",
                format!(
                    "{}:{}",
                    self.bin().display(),
                    std::env::var("PATH").expect("the tests' PATH")
                ),
            )
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        if let Some(temporary) = std::env::var_os("TMPDIR") {
            command.env("TMPDIR", temporary);
        }
        command
    }

    fn token(&self) -> String {
        let made = self
            .command(&["door", "token", "--door", "discord"])
            .output()
            .expect("teamd door token runs");
        assert!(made.status.success(), "{}", text_of(&made.stderr));
        let file = self
            .root
            .join(".local/state/agent-team/doors/discord.token");
        fs::read_to_string(file)
            .expect("the token")
            .trim()
            .to_owned()
    }

    fn serve(&self) -> Child {
        self.command(&[
            "serve",
            "--no-inbox",
            "--no-lease-watch",
            "--idle-exit",
            "60",
        ])
        .spawn()
        .expect("teamd serve starts")
    }

    fn connect(&self, service: &mut Child) -> Client {
        let started = Instant::now();
        loop {
            match Client::connect(&self.agent_runtime(), &self.records()) {
                Ok(client) => return client,
                Err(error) => {
                    if let Some(status) = service.try_wait().expect("the service's state") {
                        panic!("teamd serve ended with {status} before answering");
                    }
                    assert!(
                        started.elapsed() < START_WAIT,
                        "teamd serve did not answer: {error}"
                    );
                    thread::sleep(Duration::from_millis(20));
                }
            }
        }
    }

    fn task_file(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let path = self.worktree.join(".scratch/task").join(name);
        fs::write(&path, bytes).expect("the task's file");
        path
    }

    fn events(&self, kind: &str) -> Vec<Value> {
        self.text()
            .lines()
            .map(|line| serde_json::from_str::<Value>(line).expect("a ledger line"))
            .filter(|line| line["event"] == json!(kind))
            .collect()
    }
}

fn text_of(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes).into_owned()
}

fn terminate(service: &mut Child) -> Output {
    let status = Command::new("kill")
        .args(["-TERM", &service.id().to_string()])
        .status()
        .expect("kill runs");
    assert!(status.success());
    let started = Instant::now();
    while service.try_wait().expect("the service's state").is_none() {
        assert!(started.elapsed() < END_WAIT, "teamd serve did not end");
        thread::sleep(Duration::from_millis(20));
    }
    let mut stderr = Vec::new();
    if let Some(mut err) = service.stderr.take() {
        err.read_to_end(&mut stderr).expect("stderr reads");
    }
    let _flushed = std::io::stderr().flush();
    Output {
        status: service.wait().expect("the service ended"),
        stdout: Vec::new(),
        stderr,
    }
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
    request: PostRequest,
) -> thread::JoinHandle<Result<PostAnswer, ClientError>> {
    let runtime = home.agent_runtime();
    let records = home.records();
    thread::spawn(move || Client::connect(&runtime, &records)?.post(&request))
}

fn door_job(door: &Client, events: &mut Events) -> DoorJob {
    loop {
        match door
            .next_frame(events, Duration::from_secs(60))
            .expect("a frame")
        {
            Some(StreamFrame::Job { data }) => return data,
            Some(StreamFrame::Ledger { .. }) => {}
            None => panic!("the door's stream ended"),
        }
    }
}

fn answer(door: &Client, job: &DoorJob, result: &Value) {
    door.door_result(
        &job.id,
        &DoorJobResult(result.as_object().expect("an object").clone()),
    )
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
    let home = Home::launched("planner");
    let token = home.token();
    let question = home.task_file("q.md", b"Which of the two stays?\n");
    let image = home.task_file("shot.png", b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR");
    let mut service = home.serve();
    let client = home.connect(&mut service);
    let door =
        Client::connect_as_door(&home.agent_runtime(), &home.records(), &token).expect("the door");
    let mut jobs = door.events(None).expect("the door's stream");

    let caller = in_thread(
        &home,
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
    let elsewhere = home.root.join("q.md");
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
    assert_eq!(terminate(&mut service).status.code(), Some(0));
}

#[test]
fn a_builders_post_from_its_launchs_process_tree_is_refused_even_to_its_tasks_interview() {
    let home = Home::launched("builder");
    let question = home.task_file("q.md", b"Which of the two stays?\n");
    let mut service = home.serve();
    let client = home.connect(&mut service);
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
    assert_eq!(terminate(&mut service).status.code(), Some(0));
}

#[test]
fn a_builders_conversation_open_or_archive_from_its_launchs_process_tree_is_refused_at_once() {
    let home = Home::launched("builder");
    let mut service = home.serve();
    let client = home.connect(&mut service);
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
    assert_eq!(terminate(&mut service).status.code(), Some(0));
}

#[test]
fn a_builders_process_moves_the_lease_by_none_of_its_verbs() {
    let home = Home::launched("builder");
    let mut service = home.serve();
    let client = home.connect(&mut service);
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
    assert_eq!(terminate(&mut service).status.code(), Some(0));
}

#[test]
fn a_lease_command_is_refused_while_the_session_list_cannot_be_read() {
    let home = Home::launched("builder");
    home.unlistable_sessions();
    let mut service = home.serve();
    let client = home.connect(&mut service);
    let before = home.text();
    let refused = client.lease_renew().expect_err("a renew by who knows whom");
    assert_eq!(
        (refused.class(), refused.reason_id()),
        (Class::Unavailable, "command_failed"),
        "{refused}"
    );
    assert_eq!(home.text(), before);
    assert_eq!(terminate(&mut service).status.code(), Some(0));
}

#[test]
fn a_release_line_is_posted_in_its_thread_by_the_machine_that_just_released_and_logs_nothing() {
    let home = Home::coordinator();
    home.released_by("box-1", "abc1234", {
        home.probe_of("abc1234", Lease::released())
    });
    let token = home.token();
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let mut service = home.serve();
    let _client = home.connect(&mut service);
    let door =
        Client::connect_as_door(&home.agent_runtime(), &home.records(), &token).expect("the door");
    let mut jobs = door.events(None).expect("the door's stream");
    let before = home.text();

    let caller = in_thread(&home, release_line(&line, Some("777")));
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

    let caller = in_thread(&home, release_line(&line, None));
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
    assert_eq!(terminate(&mut service).status.code(), Some(0));
}

#[test]
fn a_release_line_is_refused_unless_this_machine_just_released_the_lease_and_no_other_holds_it() {
    let home = Home::coordinator();
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let mut service = home.serve();
    let client = home.connect(&mut service);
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
            &home.worktree.join(".scratch/task/secret.md"),
            Some("777"),
        ))
        .expect_err("a release line the scan refuses");
    assert_eq!(secret.class(), Class::Refused, "{secret}");
    assert_eq!(home.text(), before);
    assert_eq!(terminate(&mut service).status.code(), Some(0));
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
    let home = Home::coordinator();
    home.released_by(
        "box-1",
        "abc1234",
        home.probe_of("def5678", held_by_box_2()),
    );
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let mut service = home.serve();
    let client = home.connect(&mut service);
    client.lease_status().expect("the status");
    assert!(
        !home.probed().reachable,
        "teamd read an origin that answers"
    );
    let lost = client
        .post(&release_line(&line, Some("777")))
        .expect_err("a release line after another machine took the lease");
    assert_refused(&lost, LOST_TO_BOX_2);
    assert_eq!(terminate(&mut service).status.code(), Some(0));
}

#[test]
fn a_release_line_is_refused_once_another_machine_takes_the_lease_after_teamds_last_reading() {
    let home = Home::coordinator();
    let released = Lease {
        holder: Some("box-1".to_owned()),
        epoch: 1,
        ..Lease::released()
    };
    let commit = common::lease_on_origin(&home.root, &home.records(), &released);
    home.released_by("box-1", &commit, home.probe_of(&commit, released));
    let token = home.token();
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let mut service = home.serve();
    let client = home.connect(&mut service);
    let door =
        Client::connect_as_door(&home.agent_runtime(), &home.records(), &token).expect("the door");
    let mut jobs = door.events(None).expect("the door's stream");

    let caller = in_thread(&home, release_line(&line, Some("777")));
    let job = door_job(&door, &mut jobs);
    answer(
        &door,
        &job,
        &json!({"messages": [{"door": "discord", "id": "801"}]}),
    );
    caller.join().expect("the caller ends").expect("the post");

    common::push_lease(&home.records(), &held_by_box_2());
    let lost = client
        .post(&release_line(&line, Some("777")))
        .expect_err("a release line after another machine took the lease");
    assert_refused(&lost, LOST_TO_BOX_2);
    assert_eq!(terminate(&mut service).status.code(), Some(0));
}

#[test]
fn a_workers_release_line_is_refused_even_on_the_machine_that_released() {
    let home = Home::launched("planner");
    home.released_by("box-1", "abc1234", {
        home.probe_of("abc1234", Lease::released())
    });
    let line = home.task_file("release.md", b"Released at 10:00 from box-1.\n");
    let mut service = home.serve();
    let client = home.connect(&mut service);
    let refused = client
        .post(&release_line(&line, Some("777")))
        .expect_err("a planner's release line");
    assert_refused(
        &refused,
        "a planner posts only to its own task's interview conversation",
    );
    assert_eq!(terminate(&mut service).status.code(), Some(0));
}
