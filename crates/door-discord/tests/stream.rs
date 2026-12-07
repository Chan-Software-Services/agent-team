#![cfg(test)]

#[expect(
    dead_code,
    reason = "the stream tests use only part of the fake Discord the job tests share"
)]
mod fake;

use std::collections::BTreeMap;
use std::fs;
use std::path::PathBuf;
use std::sync::{Arc, mpsc as std_mpsc};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use door_discord::config::{Channels, Discord};
use door_discord::discord::Api;
use door_discord::jobs::Door;
use door_discord::serve::{self, Stream};
use fake::{FakeDiscord, ok};
use serde_json::{Value, json};
use team_api::wire::{DoorJobResult, ReplayStatus, ScheduleStatus, canonical_home, socket_path};
use team_core::door::JobKind;
use team_core::ledger::ledger_path;
use team_core::sessions::Poll;
use team_model::effect::Effects;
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
const COORDINATOR: &str = "300000000000000003";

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
            },
            standing: 0,
            unextended: false,
            sessions: Vec::new(),
            known: Vec::new(),
            effects: Effects::default(),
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
            activity: Activity::new(tokio::time::Instant::now()),
            lease: LeaseService::new(ports, home.to_path_buf(), home.to_path_buf()),
            observe: Arc::new(|| Ok(Vec::new())),
            poll: tokio::sync::Mutex::new(Poll::new()),
            code: home.to_path_buf(),
            intake: tokio::sync::Mutex::new(()),
            vcs: Arc::new(|| Err(unserved("GitHub"))),
            harness: Arc::new(|| Err(unserved("a harness"))),
            doors: Doors::new().expect("the doors"),
            keep_alive: Duration::from_secs(15),
            rechecks: teamd::words::Rechecks::channel().0,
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
    let dir = teamd.root.path().join("discord");
    fs::create_dir_all(&dir).expect("the Discord directory");
    fs::write(dir.join(".env"), format!("DISCORD_BOT_TOKEN={TOKEN}\n")).expect("the .env");
    fs::write(
        dir.join("access.json"),
        json!({"allowFrom": []}).to_string(),
    )
    .expect("the access file");
    let channels = Channels::parse(&format!("coordinator={COORDINATOR}\n"));
    Door::new(
        Api::new(discord.base()).expect("the client"),
        channels,
        Discord::new(dir),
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
    assert_eq!(
        calls[0].json(),
        json!({"content": "hello from teamd", "allowed_mentions": {"parse": ["users"]}})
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
