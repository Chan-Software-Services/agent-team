#![cfg(test)]

use std::fs::{self, Permissions};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use team_api::door::{ConversationOpenJob, DoorChannel, DoorPlace, PostJob};
use team_api::wire::DoorJobKind;
use team_model::ids::DoorKind;
use team_platform::fake::{FakePlatform, Operation};
use team_platform::socket::Hangup;
use teamd::doors::{self, Doors, Request};
use tempfile::TempDir;
use tokio::net::UnixStream;

const KEPT: &[u8] = b"a-kept-token\n";

struct Machine {
    _root: TempDir,
    platform: FakePlatform,
}

impl Machine {
    fn new() -> Machine {
        let root = TempDir::new().expect("a temporary directory");
        let platform = FakePlatform::new(root.path()).expect("the fake platform");
        Machine {
            _root: root,
            platform,
        }
    }

    fn token(&self) -> PathBuf {
        doors::token_path(&self.platform, DoorKind::Discord)
    }

    fn directory(&self) -> PathBuf {
        self.token()
            .parent()
            .expect("the token's directory")
            .to_path_buf()
    }

    fn keep(&self, bytes: &[u8]) {
        fs::create_dir_all(self.directory()).expect("the directory");
        fs::write(self.token(), bytes).expect("the token");
        set_mode(&self.directory(), 0o755);
        set_mode(&self.token(), 0o644);
    }

    fn write_token(&self, rotate: bool) -> bool {
        doors::write_token(&self.platform, DoorKind::Discord, rotate).expect("the token")
    }

    fn bytes(&self) -> Vec<u8> {
        fs::read(self.token()).expect("the token")
    }

    fn modes(&self) -> (u32, u32) {
        (mode(&self.directory()), mode(&self.token()))
    }

    fn changes(&self) -> Vec<Operation> {
        self.platform
            .operations()
            .into_iter()
            .filter(|operation| {
                matches!(
                    operation,
                    Operation::CreateDirAll { .. }
                        | Operation::MakePrivate { .. }
                        | Operation::ReplacePrivate { .. }
                        | Operation::ReplaceAtomically { .. }
                        | Operation::Remove { .. }
                )
            })
            .collect()
    }

    fn directory_made_private(&self) -> [Operation; 2] {
        [
            Operation::CreateDirAll {
                path: self.directory(),
            },
            Operation::MakePrivate {
                path: self.directory(),
            },
        ]
    }

    fn replaced(&self) -> Operation {
        Operation::ReplacePrivate {
            path: self.token(),
            bytes: self.bytes(),
        }
    }
}

fn set_mode(path: &Path, mode: u32) {
    fs::set_permissions(path, Permissions::from_mode(mode)).expect("the mode");
}

fn mode(path: &Path) -> u32 {
    fs::metadata(path).expect("the path").permissions().mode() & 0o777
}

#[test]
fn a_new_token_is_replaced_privately_into_a_private_directory() {
    let machine = Machine::new();
    assert!(machine.write_token(false));
    assert_eq!(machine.modes(), (0o700, 0o600));
    assert_eq!(machine.bytes().len(), 65);
    let [made, narrowed] = machine.directory_made_private();
    assert_eq!(machine.changes(), [made, narrowed, machine.replaced()]);
}

#[test]
fn a_kept_token_is_made_private_and_never_rewritten() {
    let machine = Machine::new();
    machine.keep(KEPT);
    assert!(!machine.write_token(false));
    assert_eq!(machine.bytes(), KEPT);
    assert_eq!(machine.modes(), (0o700, 0o600));
    let [made, narrowed] = machine.directory_made_private();
    let kept = Operation::MakePrivate {
        path: machine.token(),
    };
    assert_eq!(machine.changes(), [made, narrowed, kept]);
}

#[test]
fn rotate_replaces_a_kept_token() {
    let machine = Machine::new();
    machine.keep(KEPT);
    assert!(machine.write_token(true));
    assert_ne!(machine.bytes(), KEPT);
    assert_eq!(machine.modes(), (0o700, 0o600));
    let [made, narrowed] = machine.directory_made_private();
    assert_eq!(machine.changes(), [made, narrowed, machine.replaced()]);
}

#[test]
fn a_kept_token_that_is_not_text_is_written_over() {
    let machine = Machine::new();
    machine.keep(b"\xff\xfe\n");
    assert!(machine.write_token(false));
    assert_eq!(machine.bytes().len(), 65);
    assert_eq!(machine.modes(), (0o700, 0o600));
}

#[test]
fn a_token_that_is_not_text_is_named_as_a_problem() {
    let machine = Machine::new();
    machine.keep(b"\xff\xfe\n");
    let problems = Doors::new().reload(&machine.platform);
    assert_eq!(
        problems,
        [format!(
            "door-discord's token at {} is not text",
            machine.token().display()
        )]
    );
}

#[test]
fn a_token_that_cannot_be_read_is_named_with_the_ports_error() {
    let machine = Machine::new();
    fs::create_dir_all(machine.token()).expect("a directory where the token goes");
    let problems = Doors::new().reload(&machine.platform);
    let wanted = format!(
        "door-discord's token is unreadable: could not read {}: ",
        machine.token().display()
    );
    assert!(
        matches!(problems.as_slice(), [problem] if problem.starts_with(&wanted)),
        "{problems:?}"
    );
}

#[test]
fn a_door_with_no_token_is_no_problem() {
    let machine = Machine::new();
    let problems = Doors::new().reload(&machine.platform);
    assert_eq!(problems, Vec::<String>::new());
    assert!(machine.platform.operations().contains(&Operation::Read {
        path: machine.token()
    }));
}

#[test]
fn with_no_door_connected_a_run_ends_at_its_wait_alone_not_after_the_answer_grace() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime");
    let doors = Doors::with_limits(Duration::from_secs(5), None);
    let request = Request {
        door: DoorKind::Discord,
        what: "the post to #coordinator".to_owned(),
        work: PostJob {
            place: DoorPlace::Channel(DoorChannel::Coordinator),
            text: "the text".to_owned(),
            attachments: Vec::new(),
            mentions: Default::default(),
            mention_owner: false,
            flags: 0,
            followed_by: Vec::new(),
        }
        .into(),
        wait: Duration::from_millis(200),
    };
    let started = Instant::now();
    let ended = runtime.block_on(doors.run(request));
    assert!(ended.is_err(), "{ended:?}");
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "{:?}",
        started.elapsed()
    );
    assert_eq!(doors.pending(), 0);
}

#[test]
fn a_job_is_never_queued_for_a_caller_that_has_hung_up_and_is_sent_for_one_that_waits() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime");
    let _entered = runtime.enter();
    let doors = Doors::with_limits(Duration::from_millis(100), None);
    let mut connected = doors.connect(DoorKind::Discord);
    let opening = || Request {
        door: DoorKind::Discord,
        what: "the opening of a thread under #assistant".to_owned(),
        work: ConversationOpenJob {
            parent: DoorChannel::Assistant,
            name: "a name".to_owned(),
            from_message: None,
        }
        .into(),
        wait: Duration::from_millis(200),
    };

    let (watched, caller) = UnixStream::pair().expect("a pair");
    let gone = Hangup::of(&watched).expect("a watched caller");
    drop(caller);
    let refused = runtime
        .block_on(doors.run_for(opening(), Some(&gone)))
        .expect_err("refused");

    assert_eq!(refused.reason.id(), "conversation_refused");
    assert!(
        refused.to_string().contains(
            "the caller hung up before the opening of a thread under #assistant was sent to the door, so it was not made"
        ),
        "{refused}"
    );
    assert!(connected.jobs.try_recv().is_err());
    assert_eq!(doors.pending(), 0);

    let (watched, _caller) = UnixStream::pair().expect("a pair");
    let present = Hangup::of(&watched).expect("a watched caller");
    let unanswered = runtime.block_on(doors.run_for(opening(), Some(&present)));

    assert!(unanswered.is_err(), "no door answers: {unanswered:?}");
    assert_eq!(
        connected.jobs.try_recv().map(|job| job.kind()),
        Ok(DoorJobKind::ConversationOpen)
    );
}
