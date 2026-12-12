#![cfg(test)]

#[expect(
    dead_code,
    reason = "the stream tests use only part of the fake Discord the job tests share"
)]
mod fake;

use std::collections::{BTreeMap, HashMap, HashSet};
use std::convert::Infallible;
use std::fs;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::{Arc, Mutex, mpsc as std_mpsc};
use std::task::{Context, Poll as TaskPoll};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use door_discord::config::{Channels, Discord};
use door_discord::discord::Api;
use door_discord::jobs::Door;
use door_discord::serve::{self, Stream};
use fake::{FakeDiscord, ok};
use http_body_util::{BodyExt, Full};
use hyper::body::{Body, Bytes, Frame, Incoming};
use hyper::{Request as HttpRequest, Response};
use hyper_util::rt::TokioIo;
use serde_json::{Value, json};
use team_api::wire::{
    API_VERSION, DoorJob, DoorJobKind, DoorJobResult, DoorResultAnswer, Hello, ReplayStatus,
    ScheduleStatus, StreamFrame, canonical_home, socket_path,
};
use team_core::door::JobKind;
use team_core::ledger::ledger_path;
use team_core::sessions::Poll;
use team_model::error::{Error, Reason};
use team_model::ids::DoorKind;
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use team_platform::socket::Peer;
use teamd::api::{Activity, Identity, Job, Shared, Snapshot, connection};
use teamd::doors::{self, Doors, Request};
use teamd::lease::{LeasePorts, LeaseService, PortsFactory};
use tempfile::TempDir;
use tokio::sync::{mpsc, oneshot, watch};

const UID: u32 = 4242;
const TOKEN: &str = "fake-bot-token-for-the-stream";
const COORDINATOR: &str = "1003";

fn unserved(what: &str) -> Error {
    Error::conflict(Reason::RequestUnreadable(format!(
        "the door's test teamd serves no {what}"
    )))
}

struct Teamd {
    root: TempDir,
    home: PathBuf,
    platform: Arc<FakePlatform>,
    shared: Arc<Shared>,
    stop: Option<oneshot::Sender<()>>,
    server: Option<JoinHandle<()>>,
}

impl Drop for Teamd {
    fn drop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ignored = stop.send(());
        }
        if let Some(server) = self.server.take() {
            let _ignored = server.join();
        }
    }
}

impl Teamd {
    fn start() -> Teamd {
        let root = TempDir::new().expect("a temporary directory");
        let platform = Arc::new(FakePlatform::new(root.path()).expect("the fake platform"));
        platform.set_peer(Some(Peer {
            uid: UID,
            gid: UID,
            pid: None,
        }));
        fs::create_dir_all(platform.runtime_dir()).expect("the runtime directory");
        let home = root.path().join("records");
        fs::create_dir_all(&home).expect("the team home");
        fs::write(ledger_path(&home), "").expect("the ledger");
        let (stop, stopped) = oneshot::channel();
        let (ready, listening) = std_mpsc::channel();
        let server = {
            let platform = Arc::clone(&platform);
            let home = home.clone();
            thread::spawn(move || serve_teamd(platform, &home, stopped, &ready))
        };
        let shared = listening
            .recv_timeout(Duration::from_secs(20))
            .expect("teamd listens");
        Teamd {
            root,
            home,
            platform,
            shared,
            stop: Some(stop),
            server: Some(server),
        }
    }

    fn write_token(&self) {
        doors::write_token(self.platform.as_ref(), DoorKind::Discord, false)
            .expect("the token is written");
        assert!(self.shared.doors.reload(self.platform.as_ref()).is_empty());
    }

    fn stream(&self) -> Stream {
        Stream {
            runtime_dir: self.platform.runtime_dir(),
            team_home: self.home.clone(),
            token_file: doors::token_path(self.platform.as_ref(), DoorKind::Discord),
        }
    }

    fn run(&self, kind: JobKind, fields: Value, wait: Duration) -> Result<DoorJobResult, Error> {
        let Value::Object(fields) = fields else {
            panic!("the fields are an object");
        };
        let request = Request {
            door: DoorKind::Discord,
            kind,
            what: "the test's job".to_owned(),
            fields,
            wait,
        };
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("a runtime")
            .block_on(self.shared.doors.run(request))
    }
}

fn serve_teamd(
    platform: Arc<FakePlatform>,
    home: &std::path::Path,
    stopped: oneshot::Receiver<()>,
    ready: &std_mpsc::Sender<Arc<Shared>>,
) {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime");
    runtime.block_on(async move {
        let socket = socket_path(&platform.runtime_dir(), home).expect("a socket path");
        let listener = platform
            .listen(&socket)
            .expect("teamd listens")
            .into_tokio()
            .expect("a tokio listener");
        let (jobs, mut queue) = mpsc::channel(16);
        let (_schedule_sender, schedule) = watch::channel(ScheduleStatus {
            last_run: None,
            last_exit: None,
        });
        let (_published, snapshot) = watch::channel(Arc::new(Snapshot {
            lines: 0,
            chain_head: None,
            replay: ReplayStatus {
                total: 0,
                bad: 0,
                versions: BTreeMap::new(),
                breaks: 0,
                unreadable: 0,
            },
            standing: 0,
            unextended: false,
            sessions: Arc::default(),
            effects: Arc::default(),
            kinds: HashMap::new(),
            notices: Arc::default(),
            words: Arc::default(),
            over: HashSet::new(),
        }));
        let (stopping_sender, stopping) = watch::channel(false);
        let ports: PortsFactory = Arc::new(|| Err::<Box<dyn LeasePorts>, Error>(unserved("lease")));
        let shared = Arc::new(Shared {
            platform: platform.clone(),
            identity: Identity {
                team_home: canonical_home(home).expect("the home"),
                started_at: "2026-12-07T10:00:00Z".to_owned(),
                uid: UID,
                user: "daniel".to_owned(),
            },
            jobs,
            snapshot,
            schedule,
            beating: watch::channel(None).1,
            activity: Activity::new(tokio::time::Instant::now()),
            lease: LeaseService::new(ports, home.to_path_buf(), home.to_path_buf()),
            observe: Arc::new(|| Ok(Vec::new())),
            poll: Arc::new(tokio::sync::Mutex::new(Poll::new())),
            staging: home.join("staged"),
            code: home.to_path_buf(),
            intake: teamd::reports::Intake::default(),
            vcs: Arc::new(|| Err(unserved("GitHub"))),
            harness: Arc::new(|| Err(unserved("a harness"))),
            doors: Doors::new(),
            keep_alive: Duration::from_secs(15),
            rechecks: teamd::words::Rechecks::channel().0,
            inbox: teamd::inbox::Keeper::new(home),
            interrupted: teamd::notices::Interrupted::default(),
            acting: teamd::acting::Acting::new(canonical_home(home).expect("the home")),
            openings: tokio::sync::Mutex::default(),
        });
        tokio::spawn(async move {
            while let Some(job) = queue.recv().await {
                match job {
                    Job::Stop => break,
                    Job::Conversations { reply, .. } => {
                        let _ignored = reply.send(Err(unserved("a conversations read")));
                    }
                    Job::Append(_, _, reply) => {
                        let _ignored = reply.send(Err(unserved("an append")));
                    }
                    Job::AppendAll(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a batch")));
                    }
                    Job::Recorded { reply, .. } => {
                        let _ignored = reply.send(Err(unserved("a report")));
                    }
                    Job::Owed(reply) => {
                        let _ignored = reply.send(Err(unserved("a notice")));
                    }
                    Job::Inbox(_, reply) => {
                        let _ignored = reply.send(Err(unserved("the inbox")));
                    }
                    Job::Owes(_, reply) => {
                        let _ignored = reply.send(Err(unserved("an owe")));
                    }
                    Job::Queue(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a read of the queue")));
                    }
                    Job::Memory(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a memory")));
                    }
                    Job::Findings(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a findings change")));
                    }
                    Job::QueueChange(_, reply) => {
                        let _ignored = reply.send(Err(unserved("a change of the queue")));
                    }
                }
            }
        });
        ready.send(Arc::clone(&shared)).expect("the test waits");
        let mut stopped = stopped;
        loop {
            tokio::select! {
                accepted = listener.accept() => {
                    let (stream, _) = accepted.expect("a connection");
                    tokio::spawn(connection(Arc::clone(&shared), stream, stopping.clone()));
                }
                _ = &mut stopped => break,
            }
        }
        stopping_sender.send_replace(true);
    });
}

fn door_for(teamd: &Teamd, discord: &FakeDiscord) -> Door {
    door_at(teamd.root.path(), discord)
}

fn door_at(root: &Path, discord: &FakeDiscord) -> Door {
    let dir = root.join("discord");
    fs::create_dir_all(&dir).expect("the Discord directory");
    fs::write(dir.join(".env"), format!("DISCORD_BOT_TOKEN={TOKEN}\n")).expect("the .env");
    fs::write(
        dir.join("access.json"),
        json!({"allowFrom": []}).to_string(),
    )
    .expect("the access file");
    let channels = Channels::parse(&format!("coordinator={COORDINATOR}\n"));
    Door::new(
        Api::new(discord.base(), door_discord::discord::CALL).expect("the client"),
        channels,
        Discord::new(dir),
        root.join("staged"),
    )
}

fn start_door(teamd: &Teamd, discord: &FakeDiscord, idle: Duration) -> JoinHandle<()> {
    let door = door_for(teamd, discord);
    let stream = teamd.stream();
    thread::spawn(move || serve::serve(&door, &stream, Some(idle)))
}

#[test]
fn a_post_job_teamd_queues_goes_to_discord_through_the_door_and_its_answer_comes_back() {
    let teamd = Teamd::start();
    teamd.write_token();
    let discord = FakeDiscord::start();
    discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "900"}))],
    );
    let door = start_door(&teamd, &discord, Duration::from_secs(3));
    let DoorJobResult(answer) = teamd
        .run(
            JobKind::Post,
            json!({"place": "coordinator", "text": "hello from teamd"}),
            Duration::from_secs(15),
        )
        .expect("the door answers");
    assert_eq!(
        Value::Object(answer),
        json!({"messages": [{"door": "discord", "id": "900"}], "attachments": []})
    );
    let calls = discord.calls();
    assert_eq!(calls.len(), 1);
    let payload = calls[0].json();
    let nonce = payload["nonce"].as_str().expect("a nonce");
    assert!(nonce.len() == 22 && nonce.ends_with("-0"), "{nonce}");
    assert_eq!(
        payload,
        json!({
            "content": "hello from teamd", "allowed_mentions": {"parse": ["users"]},
            "nonce": nonce, "enforce_nonce": true,
        })
    );
    let started = Instant::now();
    door.join().expect("the door exits when idle");
    assert!(started.elapsed() < Duration::from_secs(10));
}

#[test]
fn the_door_keeps_trying_until_its_token_is_there_and_then_takes_its_job() {
    let teamd = Teamd::start();
    let discord = FakeDiscord::start();
    discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "901"}))],
    );
    let door = start_door(&teamd, &discord, Duration::from_secs(6));
    thread::sleep(Duration::from_millis(1500));
    teamd.write_token();
    let DoorJobResult(answer) = teamd
        .run(
            JobKind::Post,
            json!({"place": "coordinator", "text": "after the retry"}),
            Duration::from_secs(15),
        )
        .expect("the door answers");
    assert_eq!(
        answer["messages"],
        json!([{"door": "discord", "id": "901"}])
    );
    door.join().expect("the door exits when idle");
}

struct Frames(mpsc::UnboundedReceiver<Bytes>);

impl Body for Frames {
    type Data = Bytes;
    type Error = Infallible;

    fn poll_frame(
        mut self: Pin<&mut Self>,
        context: &mut Context<'_>,
    ) -> TaskPoll<Option<Result<Frame<Bytes>, Infallible>>> {
        self.0
            .poll_recv(context)
            .map(|bytes| bytes.map(|bytes| Ok(Frame::data(bytes))))
    }
}

type Answers = Arc<Mutex<Vec<(String, Value)>>>;

struct Twice {
    root: TempDir,
    home: PathBuf,
    token: PathBuf,
    answers: Answers,
}

impl Twice {
    fn start(job: &DoorJob) -> Twice {
        let root = TempDir::new().expect("a temporary directory");
        let home = root.path().join("records");
        let runtime_dir = root.path().join("run");
        fs::create_dir_all(&home).expect("the team home");
        fs::create_dir_all(&runtime_dir).expect("the runtime directory");
        let token = root.path().join("discord.token");
        fs::write(&token, "a-test-token\n").expect("the token");
        let socket = socket_path(&runtime_dir, &home).expect("a socket path");
        let listener = std::os::unix::net::UnixListener::bind(&socket).expect("bind");
        listener.set_nonblocking(true).expect("nonblocking");
        let answers = Answers::default();
        let hello = Hello {
            api: API_VERSION,
            team_home: canonical_home(&home).expect("the home"),
            machine: "test-pc".to_owned(),
            pid: 7,
            started_at: "2026-12-08T10:00:00Z".to_owned(),
            version: "0.1.0".to_owned(),
        };
        let frame = StreamFrame::Job { data: job.clone() }.to_sse();
        let kept = Arc::clone(&answers);
        thread::spawn(move || {
            serve_twice(listener, &hello, &frame, &kept);
        });
        Twice {
            root,
            home,
            token,
            answers,
        }
    }

    fn stream(&self) -> Stream {
        Stream {
            runtime_dir: self.root.path().join("run"),
            team_home: self.home.clone(),
            token_file: self.token.clone(),
        }
    }
}

fn serve_twice(
    listener: std::os::unix::net::UnixListener,
    hello: &Hello,
    frame: &str,
    answers: &Answers,
) {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime");
    let streams = Arc::new(Mutex::new(Vec::new()));
    runtime.block_on(async move {
        let listener = tokio::net::UnixListener::from_std(listener).expect("a tokio listener");
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                return;
            };
            let hello = serde_json::to_string(hello).expect("the hello");
            let frame = frame.to_owned();
            let answers = Arc::clone(answers);
            let streams = Arc::clone(&streams);
            tokio::spawn(async move {
                let service = hyper::service::service_fn(move |request: HttpRequest<Incoming>| {
                    let hello = hello.clone();
                    let frame = frame.clone();
                    let answers = Arc::clone(&answers);
                    let streams = Arc::clone(&streams);
                    async move {
                        let path = request.uri().path().to_owned();
                        let body = request
                            .into_body()
                            .collect()
                            .await
                            .expect("a body")
                            .to_bytes();
                        let reply = |text: String| {
                            Response::new(
                                Full::new(Bytes::from(text))
                                    .map_err(|never| match never {})
                                    .boxed(),
                            )
                        };
                        let response = if path == "/v1/hello" {
                            reply(hello)
                        } else if path == "/v1/events" {
                            let (sender, receiver) = mpsc::unbounded_channel();
                            let mut opened = streams.lock().expect("the streams");
                            if opened.is_empty() {
                                for _ in 0..2 {
                                    let _sent = sender.send(Bytes::from(frame.clone()));
                                }
                            }
                            opened.push(sender);
                            Response::new(Frames(receiver).boxed())
                        } else if let Some(id) = path.strip_prefix("/v1/door/jobs/") {
                            let result: Value = serde_json::from_slice(&body).expect("a result");
                            answers
                                .lock()
                                .expect("the answers")
                                .push((id.to_owned(), result));
                            reply(
                                serde_json::to_string(&DoorResultAnswer { id: id.to_owned() })
                                    .expect("the answer"),
                            )
                        } else {
                            panic!("the door asked for {path}");
                        };
                        Ok::<_, Infallible>(response)
                    }
                });
                let _closed = hyper::server::conn::http1::Builder::new()
                    .serve_connection(TokioIo::new(stream), service)
                    .await;
            });
        }
    });
}

#[test]
fn a_job_sent_twice_on_one_connection_is_done_once_and_its_answer_sent_twice() {
    let Value::Object(fields) = json!({"place": "coordinator", "text": "only once"}) else {
        panic!("the fields are an object");
    };
    let deadline = jiff::Timestamp::now()
        .checked_add(Duration::from_secs(60))
        .expect("a deadline");
    let job = DoorJob {
        id: "job-0000000b-1".to_owned(),
        kind: DoorJobKind::Post,
        deadline: format!("{deadline:.0}"),
        fields,
    };
    let teamd = Twice::start(&job);
    let discord = FakeDiscord::start();
    discord.on(
        &format!("POST channels/{COORDINATOR}/messages"),
        vec![ok(json!({"id": "902"})), ok(json!({"id": "903"}))],
    );
    let door = door_at(teamd.root.path(), &discord);
    serve::serve(&door, &teamd.stream(), Some(Duration::from_secs(2)));
    assert_eq!(
        discord.lines(),
        [format!("POST channels/{COORDINATOR}/messages")]
    );
    let posted = json!({"messages": [{"door": "discord", "id": "902"}], "attachments": []});
    assert_eq!(
        *teamd.answers.lock().expect("the answers"),
        vec![
            ("job-0000000b-1".to_owned(), posted.clone()),
            ("job-0000000b-1".to_owned(), posted)
        ]
    );
}
