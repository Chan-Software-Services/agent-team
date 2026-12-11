#![cfg(test)]

use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::Command;

use fetch_sites::fake::FakeDownload;
use fetch_sites::install::{Curl, Download, Installer, NotInstalled};
use fetch_sites::pins::{Contents, Pin};
use team_model::chain::sha256_hex;
use team_model::error::{Class, Error};
use team_platform::fake::{FakePlatform, Operation};
use team_platform::{Environment, Platform};

const PROGRAM: &[u8] = b"#!/bin/sh\necho yt-dlp\n";
const MODEL: &[u8] = b"the model's weights";
const WHISPER: &[u8] = b"#!/bin/sh\necho whisper\n";

struct Machine {
    root: tempfile::TempDir,
    platform: FakePlatform,
    archive: Vec<u8>,
}

impl Machine {
    fn new() -> Self {
        let root = tempfile::tempdir().unwrap();
        let bin = root.path().join("bin");
        fs::create_dir(&bin).unwrap();
        symlink("/usr/bin/tar", bin.join("tar")).unwrap();
        let platform = FakePlatform::with_environment(
            root.path(),
            Environment {
                search_path: Some(bin.into()),
                ..Environment::inside(root.path())
            },
        )
        .unwrap();
        let archive = archive(root.path());
        Self {
            root,
            platform,
            archive,
        }
    }

    fn tools(&self) -> PathBuf {
        self.platform.data_dir().join("fetch")
    }

    fn pins(&self) -> [Pin; 3] {
        [
            pin("yt-dlp", "yt-dlp-1", PROGRAM, Contents::Program),
            pin(
                "whisper-cli",
                "whisper-1",
                &self.archive,
                Contents::Archive {
                    program: "whisper-cli",
                    size: size(WHISPER),
                    sha256: sha256_hex(WHISPER).leak(),
                },
            ),
            pin("the speech model", "model.bin", MODEL, Contents::Model),
        ]
    }

    fn served(&self) -> FakeDownload {
        let pins = self.pins();
        FakeDownload::new([
            (pins[0].address, PROGRAM),
            (pins[1].address, &self.archive),
            (pins[2].address, MODEL),
        ])
    }

    fn install(&self, download: &FakeDownload) -> (Vec<String>, Result<(), NotInstalled>) {
        self.install_on(download, &self.pins(), ["linux", "x86_64"])
    }

    fn install_on(
        &self,
        download: &FakeDownload,
        pins: &[Pin],
        [os, processor]: [&'static str; 2],
    ) -> (Vec<String>, Result<(), NotInstalled>) {
        let mut lines = Vec::new();
        let ended = Installer::new(&self.platform, download)
            .on(os, processor)
            .of(pins)
            .install(&mut |step| lines.push(step.to_string()));
        (lines, ended)
    }

    fn names(&self) -> Vec<String> {
        let mut names: Vec<_> = fs::read_dir(self.tools())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        names
    }
}

fn size(bytes: &[u8]) -> u64 {
    bytes.len().try_into().unwrap()
}

fn pin(name: &'static str, place: &'static str, bytes: &[u8], contents: Contents) -> Pin {
    Pin {
        name,
        version: "1",
        address: format!("https://tools.example/{place}").leak(),
        size: size(bytes),
        sha256: sha256_hex(bytes).leak(),
        place,
        contents,
    }
}

fn archive(root: &Path) -> Vec<u8> {
    let top = root.join("packed/whisper-bin");
    fs::create_dir_all(&top).unwrap();
    fs::write(top.join("whisper-cli"), WHISPER).unwrap();
    fs::set_permissions(top.join("whisper-cli"), fs::Permissions::from_mode(0o755)).unwrap();
    fs::write(top.join("libwhisper.so.1"), "the library").unwrap();
    symlink("libwhisper.so.1", top.join("libwhisper.so")).unwrap();
    let packed = Command::new("/usr/bin/tar")
        .args(["-czf", "packed.tar.gz", "-C", "packed", "whisper-bin"])
        .current_dir(root)
        .status()
        .unwrap();
    assert!(packed.success());
    fs::read(root.join("packed.tar.gz")).unwrap()
}

fn mode(path: &Path) -> u32 {
    fs::metadata(path).unwrap().mode() & 0o777
}

#[test]
fn every_tool_is_downloaded_checked_and_put_in_its_place() {
    let machine = Machine::new();
    let (lines, ended) = machine.install(&machine.served());

    assert_eq!(ended, Ok(()));
    assert_eq!(
        lines,
        [
            "yt-dlp 1: installed",
            "whisper-cli 1: installed",
            "the speech model 1: installed",
        ]
    );
    assert_eq!(
        machine.names(),
        ["install.lock", "model.bin", "whisper-1", "yt-dlp-1"]
    );
    let tools = machine.tools();
    assert_eq!(fs::read(tools.join("yt-dlp-1")).unwrap(), PROGRAM);
    assert_eq!(mode(&tools.join("yt-dlp-1")), 0o755);
    assert_eq!(fs::read(tools.join("model.bin")).unwrap(), MODEL);
    assert_eq!(mode(&tools.join("model.bin")), 0o644);
    assert_eq!(
        fs::read(tools.join("whisper-1/whisper-cli")).unwrap(),
        WHISPER
    );
    assert_eq!(mode(&tools.join("whisper-1/whisper-cli")), 0o755);
    assert_eq!(
        fs::read(tools.join("whisper-1/libwhisper.so")).unwrap(),
        b"the library"
    );
}

#[test]
fn a_second_run_changes_nothing() {
    let machine = Machine::new();
    machine.install(&machine.served()).1.unwrap();
    let inodes = || {
        machine
            .pins()
            .map(|pin| fs::metadata(pin.installed(&machine.tools()).path).unwrap())
            .map(|metadata| (metadata.ino(), metadata.ctime(), metadata.ctime_nsec()))
    };
    let before = inodes();

    let again = machine.served();
    let (lines, ended) = machine.install(&again);

    assert_eq!(ended, Ok(()));
    assert_eq!(
        lines,
        [
            "yt-dlp 1: already there",
            "whisper-cli 1: already there",
            "the speech model 1: already there",
        ]
    );
    assert_eq!(again.asked(), Vec::<String>::new());
    assert_eq!(inodes(), before);
}

#[test]
fn a_short_file_is_refused_naming_the_tool_and_leaves_nothing() {
    for at in 0..3 {
        let machine = Machine::new();
        let pin = machine.pins()[at];
        let short = machine.served().cut_short(pin.address, 5);

        let (lines, ended) = machine.install(&short);

        let refused = ended.unwrap_err();
        assert_eq!(
            refused.to_string(),
            format!(
                "{} was not installed: the download is 5 bytes, and the pinned one is {}",
                pin.name, pin.size
            )
        );
        assert_eq!(Error::from(refused).class, Class::Unavailable);
        assert_eq!(lines.len(), at);
        let mut left = vec!["install.lock", "yt-dlp-1", "whisper-1"];
        left.truncate(at + 1);
        left.sort_unstable();
        assert_eq!(machine.names(), left);
    }
}

#[test]
fn a_changed_file_is_refused_naming_the_tool_and_leaves_nothing() {
    for at in 0..3 {
        let machine = Machine::new();
        let pin = machine.pins()[at];
        let changed = machine.served().changed(pin.address);

        let (lines, ended) = machine.install(&changed);

        assert_eq!(
            ended.unwrap_err().to_string(),
            format!(
                "{} was not installed: the download's sha256 is not the pinned one",
                pin.name
            )
        );
        assert_eq!(lines.len(), at);
        assert!(!machine.names().contains(&pin.place.to_owned()));
        assert_eq!(machine.names().len(), at + 1);
    }
}

#[test]
fn a_failed_download_says_why_and_the_next_run_goes_on_from_there() {
    let machine = Machine::new();
    let pins = machine.pins();
    let without = FakeDownload::new([(pins[0].address, PROGRAM)]);
    let (lines, ended) = machine.install(&without);
    assert_eq!(
        ended.unwrap_err().to_string(),
        "whisper-cli was not downloaded: the fake serves nothing there"
    );
    assert_eq!(lines, ["yt-dlp 1: installed"]);
    assert_eq!(machine.names(), ["install.lock", "yt-dlp-1"]);

    let (lines, ended) = machine.install(&machine.served());
    assert_eq!(ended, Ok(()));
    assert_eq!(lines[0], "yt-dlp 1: already there");
    assert_eq!(lines[1], "whisper-cli 1: installed");
}

#[test]
fn another_system_or_processor_is_refused_before_anything_is_made() {
    for machine_is in [["macos", "x86_64"], ["linux", "aarch64"]] {
        let machine = Machine::new();
        let download = machine.served();
        let (lines, ended) = machine.install_on(&download, &machine.pins(), machine_is);
        let refused = ended.unwrap_err();
        assert_eq!(
            refused.to_string(),
            "no pinned build of yt-dlp for this machine"
        );
        assert_eq!(Error::from(refused).class, Class::Unavailable);
        assert_eq!(lines, Vec::<String>::new());
        assert_eq!(download.asked(), Vec::<String>::new());
        assert!(!machine.platform.data_dir().exists());
    }
}

#[test]
fn a_second_install_at_the_same_time_is_refused_by_the_lock() {
    let machine = Machine::new();
    fs::create_dir_all(machine.tools()).unwrap();
    let held = machine
        .platform
        .lock_exclusive(&machine.tools().join("install.lock"), None)
        .unwrap();
    let download = machine.served();

    let (lines, ended) = machine.install(&download);

    assert_eq!(Error::from(ended.unwrap_err()).class, Class::Conflict);
    assert_eq!(lines, Vec::<String>::new());
    assert_eq!(download.asked(), Vec::<String>::new());
    drop(held);
    assert_eq!(machine.install(&download).1, Ok(()));
}

#[test]
fn what_is_wrong_at_a_place_and_what_a_killed_run_left_are_replaced() {
    let machine = Machine::new();
    let tools = machine.tools();
    fs::create_dir_all(tools.join("whisper-1/old")).unwrap();
    fs::write(tools.join("whisper-1/whisper-cli"), "cut").unwrap();
    fs::create_dir_all(tools.join(".whisper-1.unpacking/old")).unwrap();
    fs::write(tools.join(".yt-dlp-1.partial"), "half of a longer one").unwrap();
    let same_size = vec![b'x'; MODEL.len()];
    fs::write(tools.join("model.bin"), same_size).unwrap();
    fs::create_dir(tools.join("yt-dlp-1")).unwrap();

    let (lines, ended) = machine.install(&machine.served());

    assert_eq!(ended, Ok(()));
    assert!(lines.iter().all(|line| line.ends_with(": installed")));
    assert_eq!(
        machine.names(),
        ["install.lock", "model.bin", "whisper-1", "yt-dlp-1"]
    );
    assert_eq!(fs::read(tools.join("model.bin")).unwrap(), MODEL);
    assert!(!tools.join("whisper-1/old").exists());
}

#[test]
fn a_wrong_file_does_not_outlive_a_failed_download_of_the_right_one() {
    let machine = Machine::new();
    fs::create_dir_all(machine.tools()).unwrap();
    fs::write(machine.tools().join("yt-dlp-1"), "an older build").unwrap();
    machine.install(&FakeDownload::new([])).1.unwrap_err();
    assert_eq!(machine.names(), ["install.lock"]);
}

#[test]
fn a_program_that_lost_its_mode_is_installed_again() {
    let machine = Machine::new();
    machine.install(&machine.served()).1.unwrap();
    let program = machine.tools().join("yt-dlp-1");
    fs::set_permissions(&program, fs::Permissions::from_mode(0o644)).unwrap();

    let (lines, ended) = machine.install(&machine.served());

    assert_eq!(ended, Ok(()));
    assert_eq!(lines[0], "yt-dlp 1: installed");
    assert_eq!(mode(&program), 0o755);
}

#[test]
fn an_archive_that_does_not_hold_its_program_is_refused() {
    let machine = Machine::new();
    let mut pins = machine.pins();
    let mut unpacked = |contents: Contents, bytes: &[u8]| {
        pins[1] = Pin {
            contents,
            size: size(bytes),
            sha256: sha256_hex(bytes).leak(),
            ..pins[1]
        };
        let download = FakeDownload::new([(pins[0].address, PROGRAM), (pins[1].address, bytes)]);
        let (_, ended) = machine.install_on(&download, &pins, ["linux", "x86_64"]);
        assert_eq!(machine.names(), ["install.lock", "yt-dlp-1"]);
        ended.unwrap_err().to_string()
    };
    let contents = |program, bytes: &[u8]| Contents::Archive {
        program,
        size: size(bytes),
        sha256: sha256_hex(bytes).leak(),
    };
    for other in [
        contents("whisper-cli", b"another program"),
        contents("not-there", WHISPER),
    ] {
        assert_eq!(
            unpacked(other, &machine.archive),
            "whisper-cli was not unpacked: the archive does not hold the pinned program"
        );
    }
    let no_archive = unpacked(contents("whisper-cli", WHISPER), b"no archive at all");
    assert!(
        no_archive.starts_with("whisper-cli was not unpacked: "),
        "{no_archive}"
    );
    #[cfg(target_os = "linux")]
    assert!(no_archive.contains("gzip"), "{no_archive}");
}

#[test]
fn a_machine_without_tar_says_so() {
    let machine = Machine::new();
    fs::remove_file(machine.root.path().join("bin/tar")).unwrap();
    let (_, ended) = machine.install(&machine.served());
    assert_eq!(
        ended.unwrap_err().to_string(),
        "whisper-cli was not unpacked: tar is not on PATH"
    );
}

fn stand_in_curl(machine: &Machine, script: &str) {
    let curl = machine.root.path().join("bin/curl");
    fs::write(&curl, format!("#!/bin/sh\n{script}\n")).unwrap();
    fs::set_permissions(&curl, fs::Permissions::from_mode(0o755)).unwrap();
}

#[test]
fn curl_downloads_over_https_alone_within_the_pinned_size() {
    let machine = Machine::new();
    stand_in_curl(
        &machine,
        "while [ \"$1\" != --output ]; do shift; done; printf bytes >\"$2\"",
    );
    let to = machine.root.path().join("to");

    Curl::new(&machine.platform)
        .download("https://tools.example/a", 5, &to)
        .unwrap();

    assert_eq!(fs::read(&to).unwrap(), b"bytes");
    let spawned: Vec<_> = machine
        .platform
        .operations()
        .into_iter()
        .filter_map(|operation| {
            if let Operation::Spawn { spec } = operation {
                Some(spec)
            } else {
                None
            }
        })
        .collect();
    let [spec] = spawned.as_slice() else {
        panic!("{spawned:?}")
    };
    assert_eq!(spec.args[0], "-q");
    let words = |from: &[&str]| from.iter().map(OsString::from).collect::<Vec<_>>();
    for pair in [
        ["--proto", "=https"],
        ["--proto-redir", "=https"],
        ["--max-filesize", "5"],
    ] {
        assert!(
            spec.args.windows(2).any(|two| two == words(&pair)),
            "{pair:?}"
        );
    }
    assert!(
        spec.args
            .ends_with(&words(&["--", "https://tools.example/a"]))
    );
    for (name, _) in std::env::vars_os() {
        assert!(
            name == "PATH" || spec.unset_environment.contains(&name),
            "{}",
            name.display()
        );
    }
    assert_eq!(spec.environment, [("PATH".into(), "/usr/bin:/bin".into())]);
}

#[test]
fn curls_failure_is_its_own_line_or_its_exit_code() {
    let machine = Machine::new();
    let to = machine.root.path().join("to");
    let says = |script: &str| {
        stand_in_curl(&machine, script);
        Curl::new(&machine.platform)
            .download("https://tools.example/a", 5, &to)
            .unwrap_err()
    };
    assert_eq!(says("echo 'curl: (22) 404' >&2; exit 22"), "curl: (22) 404");
    assert_eq!(says("exit 7"), "curl exited 7");
    fs::remove_file(machine.root.path().join("bin/curl")).unwrap();
    assert_eq!(
        Curl::new(&machine.platform)
            .download("https://tools.example/a", 5, &to)
            .unwrap_err(),
        "curl is not on PATH"
    );
}
