#![cfg(test)]

use std::fs::{self, Permissions};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use fetch_sites::capability::Capabilities;
use fetch_sites::fake::FakeRunner;
use fetch_sites::install;
use fetch_sites::pins::{Contents, PINS, Pin, SPEECH_MODEL, VOICE_MODEL, WHISPER, YT_DLP};
use team_fetch::failure::{Failure, Tool};
use team_fetch::fetcher::{Capability, Extent};
use team_fetch::link::Kind;
use team_model::chain::sha256_hex;
use team_platform::Environment;
use team_platform::fake::FakePlatform;

const KINDS: [Kind; 5] = [
    Kind::Reel,
    Kind::Video,
    Kind::Paper,
    Kind::Repository,
    Kind::Web,
];
const READABILITY: &str = "servers/node_modules/@mozilla/readability/package.json";
const LINKEDOM: &str = "servers/node_modules/linkedom/package.json";

struct Machine {
    root: tempfile::TempDir,
    platform: FakePlatform,
    runner: FakeRunner,
    pins: [Pin; 4],
}

impl Machine {
    fn whole() -> Self {
        let root = tempfile::tempdir().unwrap();
        let platform = FakePlatform::with_environment(
            root.path(),
            Environment {
                search_path: Some(root.path().join("bin").into()),
                ..Environment::inside(root.path())
            },
        )
        .unwrap();
        let machine = Self {
            root,
            platform,
            runner: FakeRunner::new([]),
            pins: PINS.map(small),
        };
        for program in ["bwrap", "bash", "node", "google-chrome"] {
            machine.put(&format!("bin/{program}"), "x", 0o755);
        }
        for program in ["curl", "ffmpeg", "ffprobe", "pdftotext"] {
            machine.put(&format!("system/{program}"), "x", 0o755);
        }
        for package in [READABILITY, LINKEDOM] {
            machine.put(package, "{}", 0o644);
        }
        for pin in &machine.pins {
            let mode = if matches!(pin.contents, Contents::Model) {
                0o644
            } else {
                0o755
            };
            write(&machine.pinned(pin), pin.name, mode);
        }
        machine
    }

    fn without(places: &[&str]) -> Self {
        let machine = Self::whole();
        for place in places {
            fs::remove_file(machine.at(place)).unwrap();
        }
        machine
    }

    fn without_pin(pin: &Pin) -> Self {
        let machine = Self::whole();
        fs::remove_file(machine.pinned(pin)).unwrap();
        machine
    }

    fn at(&self, place: &str) -> PathBuf {
        self.root.path().join(place)
    }

    fn pinned(&self, pin: &Pin) -> PathBuf {
        pin.installed(&install::tools(&self.platform)).path
    }

    fn put(&self, place: &str, text: &str, mode: u32) {
        write(&self.at(place), text, mode);
    }

    fn can(&self, kind: Kind) -> Capability {
        Capabilities::new(&self.platform, &self.runner, &self.at("servers"))
            .with_system_programs_in(&self.at("system"))
            .with_pins(&self.pins)
            .of(kind)
    }

    fn all(&self) -> Vec<(Kind, Capability)> {
        KINDS.map(|kind| (kind, self.can(kind))).into()
    }
}

fn small(pin: Pin) -> Pin {
    let size = pin.name.len().try_into().unwrap();
    let sha256 = sha256_hex(pin.name.as_bytes()).leak();
    match pin.contents {
        Contents::Program | Contents::Model => Pin {
            size,
            sha256,
            ..pin
        },
        Contents::Archive { program, .. } => Pin {
            contents: Contents::Archive {
                program,
                size,
                sha256,
            },
            ..pin
        },
    }
}

fn write(path: &Path, text: &str, mode: u32) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, text).unwrap();
    fs::set_permissions(path, Permissions::from_mode(mode)).unwrap();
}

fn whole() -> Capability {
    naming(Extent::Whole, &[])
}

fn naming(extent: Extent, missing: &[&'static str]) -> Capability {
    Capability {
        extent,
        missing: missing
            .iter()
            .map(|name| Tool {
                name,
                installable: PINS.iter().any(|pin| pin.name == *name),
            })
            .collect(),
    }
}

fn with(changed: &[(Kind, Capability)]) -> Vec<(Kind, Capability)> {
    KINDS
        .map(|kind| {
            let found = changed.iter().find(|(changed, _)| *changed == kind);
            (kind, found.map_or_else(whole, |(_, can)| can.clone()))
        })
        .into()
}

#[test]
fn a_machine_with_every_tool_fetches_every_kind_whole() {
    assert_eq!(Machine::whole().all(), with(&[]));
}

#[test]
fn no_kind_is_fetched_without_what_the_sandbox_needs() {
    for (place, name) in [("bin/bwrap", "bubblewrap"), ("bin/bash", "bash")] {
        let none = naming(Extent::None, &[name]);
        assert_eq!(
            Machine::without(&[place]).all(),
            KINDS.map(|kind| (kind, none.clone()))
        );
    }
}

#[test]
fn no_kind_is_fetched_where_the_sandbox_does_not_start() {
    let machine = Machine {
        runner: FakeRunner::unavailable(Failure::SandboxNotStarted { line: None }),
        ..Machine::whole()
    };
    let none = naming(Extent::None, &["a sandbox that starts"]);
    assert_eq!(machine.all(), KINDS.map(|kind| (kind, none.clone())));
}

#[test]
fn each_kind_names_the_tools_it_cannot_do_without() {
    for (place, name, kinds) in [
        (
            "system/curl",
            "curl",
            [Kind::Paper, Kind::Repository, Kind::Web].as_slice(),
        ),
        ("system/pdftotext", "pdftotext", &[Kind::Paper]),
        ("bin/node", "Node", &[Kind::Video, Kind::Paper, Kind::Web]),
        (
            READABILITY,
            "the npm package @mozilla/readability",
            &[Kind::Paper, Kind::Web],
        ),
        (
            LINKEDOM,
            "the npm package linkedom",
            &[Kind::Paper, Kind::Web],
        ),
    ] {
        let none = naming(Extent::None, &[name]);
        let expected: Vec<_> = kinds.iter().map(|kind| (*kind, none.clone())).collect();
        assert_eq!(Machine::without(&[place]).all(), with(&expected), "{name}");
    }

    let none = naming(Extent::None, &["yt-dlp"]);
    assert_eq!(
        Machine::without_pin(&YT_DLP).all(),
        with(&[(Kind::Reel, none.clone()), (Kind::Video, none)])
    );
}

#[test]
fn without_a_speech_tool_a_reel_is_its_caption_alone_and_a_video_keeps_its_captions() {
    let missing = |machine: Machine, name| {
        assert_eq!(
            machine.all(),
            with(&[
                (Kind::Reel, naming(Extent::CaptionAlone, &[name])),
                (Kind::Video, naming(Extent::Whole, &[name])),
            ]),
            "{name}"
        );
    };
    for name in ["ffmpeg", "ffprobe"] {
        missing(Machine::without(&[&format!("system/{name}")]), name);
    }
    for pin in [WHISPER, SPEECH_MODEL, VOICE_MODEL] {
        missing(Machine::without_pin(&pin), pin.name);
    }
}

#[test]
fn chrome_is_any_of_its_names_and_a_page_is_read_without_it() {
    let machine = Machine::without(&["bin/google-chrome"]);
    assert_eq!(
        machine.all(),
        with(&[(Kind::Web, naming(Extent::Whole, &["Chrome"]))])
    );
    for name in [
        "google-chrome-stable",
        "google-chrome",
        "chromium",
        "chromium-browser",
    ] {
        let machine = Machine::without(&["bin/google-chrome"]);
        machine.put(&format!("bin/{name}"), "x", 0o755);
        assert_eq!(machine.can(Kind::Web), whole(), "{name}");
    }
}

#[test]
fn what_stops_a_fetch_is_named_before_what_only_lessens_it() {
    let machine = Machine::without(&["system/ffmpeg", "bin/bwrap", "bin/google-chrome"]);
    fs::remove_file(machine.pinned(&YT_DLP)).unwrap();
    assert_eq!(
        machine.can(Kind::Reel),
        naming(Extent::None, &["bubblewrap", "yt-dlp", "ffmpeg"])
    );
    assert_eq!(
        machine.can(Kind::Web),
        naming(Extent::None, &["bubblewrap", "Chrome"])
    );
}

#[test]
fn a_tool_of_another_size_or_that_cannot_run_is_missing() {
    let machine = Machine::whole();
    write(&machine.pinned(&YT_DLP), "yt-dl", 0o755);
    write(&machine.pinned(&SPEECH_MODEL), "", 0o644);
    machine.put("system/ffmpeg", "x", 0o644);
    assert_eq!(
        machine.can(Kind::Reel),
        naming(Extent::None, &["yt-dlp", "ffmpeg", "the speech model"])
    );
}

#[test]
fn a_program_a_stage_could_not_see_does_not_count() {
    let machine = Machine::without(&["system/curl"]);
    machine.put("bin/curl", "x", 0o755);
    assert_eq!(
        machine.can(Kind::Repository),
        naming(Extent::None, &["curl"])
    );
}

#[test]
fn a_tool_of_the_pinned_size_with_other_bytes_is_missing() {
    let machine = Machine::whole();
    write(&machine.pinned(&YT_DLP), "yt-dlq", 0o755);
    write(&machine.pinned(&WHISPER), "whisper-clj", 0o755);
    assert_eq!(
        machine.can(Kind::Reel),
        naming(Extent::None, &["yt-dlp", "whisper-cli"])
    );
}
