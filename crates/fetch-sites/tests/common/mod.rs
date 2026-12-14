#![allow(
    dead_code,
    unreachable_pub,
    reason = "each test file uses its own part of this module"
)]

use std::fs::{self, Permissions};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use fetch_sites::capability::Capabilities;
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::install;
use fetch_sites::pins::{Contents, PINS, Pin};
use fetch_sites::stage::Stage;
use team_fetch::record::Fetched;
use team_model::chain::sha256_hex;
use team_platform::fake::FakePlatform;
use team_platform::{Environment, Platform};

pub const READABILITY: &str = "servers/node_modules/@mozilla/readability/package.json";
pub const LINKEDOM: &str = "servers/node_modules/linkedom/package.json";

pub const SPOKEN: &str = "\n[00:00:00.000 --> 00:00:02.480]   Start with a square sheet.\n[00:00:12.640 --> 00:00:14.000]   Fold it in half.\n";
pub const HEARD: &str = "0:00 Start with a square sheet.\n0:12 Fold it in half.";
pub const A_SECOND: u64 = 32_000;
pub const WAV_HEADER: u64 = 44;
pub const YT_DLP_FLAGS: [&str; 11] = [
    "--ignore-config",
    "--no-plugin-dirs",
    "--no-remote-components",
    "--no-cache-dir",
    "--no-playlist",
    "--proxy",
    "http://127.0.0.1:3128",
    "--socket-timeout",
    "20",
    "--retries",
    "2",
];

pub struct Machine {
    pub root: tempfile::TempDir,
    pub platform: FakePlatform,
    pub runner: FakeRunner,
    pub pins: [Pin; 4],
}

impl Machine {
    pub fn whole() -> Self {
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
        let looked_for = machine.platform.state_dir().join("fetch/yt-dlp.last");
        write(&looked_for, "2026-09-21T00:00:00Z\n", 0o644);
        fs::create_dir_all(machine.platform.temp_dir()).unwrap();
        machine
    }

    pub fn without(places: &[&str]) -> Self {
        let machine = Self::whole();
        for place in places {
            fs::remove_file(machine.at(place)).unwrap();
        }
        machine
    }

    pub fn without_pin(pin: &Pin) -> Self {
        let machine = Self::whole();
        fs::remove_file(machine.pinned(pin)).unwrap();
        machine
    }

    pub fn at(&self, place: &str) -> PathBuf {
        self.root.path().join(place)
    }

    pub fn pinned(&self, pin: &Pin) -> PathBuf {
        pin.installed(&install::tools(&self.platform)).path
    }

    pub fn put(&self, place: &str, text: &str, mode: u32) {
        write(&self.at(place), text, mode);
    }

    pub fn capabilities(&self) -> Capabilities<'_> {
        Capabilities::new(&self.platform, &self.runner, &self.at("servers"))
            .with_system_programs_in(&self.at("system"))
            .with_pins(&self.pins)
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

pub fn write(path: &Path, text: &str, mode: u32) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, text).unwrap();
    fs::set_permissions(path, Permissions::from_mode(mode)).unwrap();
}

pub fn arguments(stage: &Stage) -> Vec<&str> {
    stage.args.iter().map(|arg| arg.to_str().unwrap()).collect()
}

pub fn value_of<'a>(stage: &'a Stage, flag: &str) -> &'a str {
    let args = arguments(stage);
    args[args.iter().position(|arg| *arg == flag).unwrap() + 1]
}

pub fn programs(stages: &[Stage]) -> Vec<&str> {
    stages
        .iter()
        .map(|stage| stage.program.file_name().unwrap().to_str().unwrap())
        .collect()
}

pub fn missing(fetched: &Fetched) -> Vec<String> {
    fetched.missing.iter().map(ToString::to_string).collect()
}

pub fn probed() -> Recorded {
    Recorded::printing("audio\n")
}

pub fn converted(number: usize, seconds: u64) -> Recorded {
    Recorded::printing("").leaving_length(
        format!("audio-{number}.wav"),
        WAV_HEADER + seconds * A_SECOND,
    )
}

pub fn spoken(words: &str) -> Recorded {
    Recorded::printing(words)
}

pub fn still(width: usize, height: usize, colour: [u8; 3]) -> Recorded {
    let header = format!("P6\n{width} {height}\n255\n").into_bytes();
    Recorded::printing([header, colour.repeat(width * height)].concat())
}

pub fn readings(fifths: u64, background: &str, changes: &[(u64, &str)]) -> Recorded {
    let lines = (0..fifths).map(|frame| {
        let time = match frame % 5 {
            0 => (frame / 5).to_string(),
            part => format!("{}.{}", frame / 5, part * 2),
        };
        let score = changes
            .iter()
            .find(|(at, _)| *at == frame)
            .map_or(background, |(_, score)| score);
        format!("frame:{frame:<4} pts:{frame:<7} pts_time:{time}\nlavfi.scene_score={score}\n")
    });
    Recorded::printing(lines.collect::<String>())
}
