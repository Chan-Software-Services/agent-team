#![cfg(test)]

use std::fs::{self, Permissions};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use team_model::ids::DoorKind;
use team_platform::fake::{FakePlatform, Operation};
use teamd::doors::{self, Doors};
use tempfile::TempDir;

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
    let problems = Doors::new().expect("the doors").reload(&machine.platform);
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
    let problems = Doors::new().expect("the doors").reload(&machine.platform);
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
    let problems = Doors::new().expect("the doors").reload(&machine.platform);
    assert_eq!(problems, Vec::<String>::new());
    assert!(machine.platform.operations().contains(&Operation::Read {
        path: machine.token()
    }));
}
