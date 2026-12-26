#![cfg(test)]

mod common;

use std::fs;
use std::path::{Path, PathBuf};
use std::thread;
use std::time::Duration;

use common::{Machine, YT_DLP_FLAGS, arguments, programs, value_of, write};
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::install;
use fetch_sites::reel::Reel;
use fetch_sites::stage::{Ran, Runner, Stage};
use fetch_sites::video::Video;
use serde_json::json;
use team_clock::{Clock, FakeClock, Timestamp};
use team_fetch::failure::Failure;
use team_fetch::fetcher::Fetcher;
use team_fetch::link::Link;
use team_fetch::record::Fetched;
use team_model::chain::sha256_hex;
use team_platform::Platform;

const REEL: &str = "https://www.instagram.com/reel/Cinvented01/";
const PINNED: &str = "2026.12.06";
const NEWER: &str = "2026.12.20";
const PROGRAM: &str = "a newer yt-dlp";
const NOW: i64 = 1_790_000_000;

struct Desk {
    machine: Machine,
    clock: FakeClock,
}

impl Desk {
    fn new(answers: impl IntoIterator<Item = Recorded>) -> Self {
        let machine = Machine {
            runner: FakeRunner::new(answers),
            ..Machine::whole()
        };
        let desk = Self {
            machine,
            clock: FakeClock::new(Timestamp::from_second(NOW).unwrap()),
        };
        fs::remove_file(desk.looked_for()).unwrap();
        desk
    }

    fn looked_for(&self) -> PathBuf {
        self.machine.platform.state_dir().join("fetch/yt-dlp.last")
    }

    fn reel(&self) -> Result<Fetched, Failure> {
        self.reel_by(&self.machine.runner)
    }

    fn reel_by(&self, runner: &dyn Runner) -> Result<Fetched, Failure> {
        let work = tempfile::tempdir().unwrap();
        let machine = &self.machine;
        Reel::new(
            &machine.platform,
            runner,
            &self.clock,
            machine.capabilities(),
            work.path(),
        )
        .fetch(&Link::parse(REEL)?)
    }

    fn stages(&self) -> Vec<Stage> {
        self.machine.runner.stages()
    }

    fn held(&self) -> Vec<String> {
        let tools = fs::read_dir(install::tools(&self.machine.platform)).unwrap();
        let mut held: Vec<_> = tools
            .map(|entry| entry.unwrap().file_name().into_string().unwrap())
            .filter(|name| name.contains("yt-dlp"))
            .collect();
        held.sort();
        held
    }
}

fn caption() -> Recorded {
    let place = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/reel/silent.json");
    Recorded::printing(fs::read_to_string(place).unwrap()).reaching("www.instagram.com")
}

fn latest(version: &str) -> Recorded {
    Recorded::printing(json!({ "tag_name": version }).to_string()).reaching("api.github.com")
}

fn release(version: &str, program: &str) -> [Recorded; 6] {
    let sums = format!(
        "{}  yt-dlp\n{}  yt-dlp_linux\n",
        sha256_hex(b"another"),
        sha256_hex(program.as_bytes())
    );
    [
        latest(version),
        Recorded::printing("")
            .leaving("SHA2-256SUMS", sums)
            .reaching("github.com"),
        Recorded::printing("").leaving("SHA2-256SUMS.sig", "signed"),
        Recorded::printing(""),
        Recorded::printing("").leaving("yt-dlp_linux", program),
        Recorded::printing(format!("{version}\n")),
    ]
}

const A_DAY: Duration = Duration::from_secs(24 * 60 * 60);

fn version_used(fetched: &Fetched) -> &str {
    fetched.tools["yt-dlp"].as_str()
}

#[test]
fn a_reel_is_read_by_the_newest_signed_release() {
    let answers = release(NEWER, PROGRAM).into_iter().chain([caption()]);
    let desk = Desk::new(answers);

    let fetched = desk.reel().unwrap();

    assert_eq!(version_used(&fetched), NEWER);
    let stages = desk.stages();
    assert_eq!(
        programs(&stages),
        ["curl", "curl", "curl", "gpgv", "curl", "yt-dlp", "yt-dlp"]
    );
    let networked: Vec<_> = stages.iter().map(|it| it.network.is_some()).collect();
    assert_eq!(networked, [true, true, true, false, true, false, true]);
    let used = &stages[6].read_only[0].from;
    assert_eq!(fs::read_to_string(used).unwrap(), PROGRAM);
    assert_eq!(
        desk.held(),
        ["yt-dlp-2026.12.06", "yt-dlp-2026.12.20", "yt-dlp.versions"]
    );
    let hosts: Vec<_> = fetched.hosts.iter().map(ToString::to_string).collect();
    assert_eq!(hosts, ["api.github.com", "github.com", "www.instagram.com"]);
}

#[test]
fn a_look_within_24_hours_of_the_last_asks_nothing() {
    let answers = [
        latest(PINNED),
        caption(),
        caption(),
        latest(PINNED),
        caption(),
    ];
    let desk = Desk::new(answers);

    desk.reel().unwrap();
    desk.clock.advance(A_DAY - Duration::from_secs(60));
    desk.reel().unwrap();
    assert_eq!(programs(&desk.stages()), ["curl", "yt-dlp", "yt-dlp"]);

    desk.clock.advance(Duration::from_secs(120));
    desk.reel().unwrap();
    let asked = ["curl", "yt-dlp", "yt-dlp", "curl", "yt-dlp"];
    assert_eq!(programs(&desk.stages()), asked);
}

#[test]
fn a_last_look_the_clock_has_not_reached_asks_again() {
    let desk = Desk::new([latest(PINNED), caption(), caption()]);
    write(&desk.looked_for(), "2031-01-01T00:00:00Z\n", 0o644);

    desk.reel().unwrap();
    desk.reel().unwrap();

    assert_eq!(programs(&desk.stages()), ["curl", "yt-dlp", "yt-dlp"]);
}

#[test]
fn a_release_that_is_not_proved_leaves_the_current_version() {
    let [latest_is, sums, signature, accepted, program, starts] = release(NEWER, PROGRAM);
    let gpgv_refuses = Recorded::printing("").exiting(1).saying("BAD signature");
    let not_listed = format!("{}  yt-dlp\n", sha256_hex(PROGRAM.as_bytes()));
    let missing = Recorded::printing("").exiting(22);
    let whole = [latest_is, sums, signature, accepted, program, starts];
    let refused = [
        ("GitHub does not answer", 0, missing.clone(), 1),
        ("an answer with no release", 0, Recorded::printing("{}"), 1),
        (
            "a name that is no release name",
            0,
            latest("../2026.12.20"),
            1,
        ),
        ("the version in use", 0, latest(PINNED), 1),
        ("an older version", 0, latest("2026.11.30"), 1),
        ("no checksum list", 1, missing.clone(), 2),
        ("no signature", 2, missing.clone(), 3),
        ("a wrong signature", 3, gpgv_refuses, 4),
        (
            "a list without the program",
            1,
            Recorded::printing("").leaving("SHA2-256SUMS", not_listed),
            4,
        ),
        ("no program", 4, missing.clone(), 5),
        (
            "a wrong hash",
            4,
            Recorded::printing("").leaving("yt-dlp_linux", "something else"),
            5,
        ),
        ("a program that does not start", 5, missing, 6),
        (
            "a program that says another version",
            5,
            Recorded::printing("2026.12.06\n"),
            6,
        ),
    ];
    for (why, at, answer, asked) in refused {
        let mut answers = whole.to_vec();
        answers[at] = answer;
        answers.truncate(asked);
        let desk = Desk::new(answers.into_iter().chain([caption()]));

        let fetched = desk.reel().unwrap();

        assert_eq!(version_used(&fetched), PINNED, "{why}");
        assert_eq!(desk.stages().len(), asked + 1, "{why}");
        assert_eq!(desk.held(), ["yt-dlp-2026.12.06"], "{why}");
        let used = &desk.stages()[asked].read_only[0].from;
        assert_eq!(fs::read_to_string(used).unwrap(), "yt-dlp", "{why}");
        assert_eq!(
            fs::read_to_string(desk.looked_for()).unwrap().trim(),
            desk.clock.now().to_string()
        );
    }
}

#[test]
fn the_signature_and_the_program_are_tried_with_no_network() {
    let desk = Desk::new(release(NEWER, PROGRAM).into_iter().chain([caption()]));

    desk.reel().unwrap();

    let stages = desk.stages();
    let asked: Vec<_> = stages[..5]
        .iter()
        .filter(|stage| stage.network.is_some())
        .map(|stage| *arguments(stage).last().unwrap())
        .collect();
    assert_eq!(
        asked,
        [
            "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest",
            "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.20/SHA2-256SUMS",
            "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.20/SHA2-256SUMS.sig",
            "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.20/yt-dlp_linux",
        ]
    );
    let gpgv = &stages[3];
    assert_eq!(gpgv.program, Path::new("/usr/bin/gpgv"));
    assert_eq!(
        arguments(gpgv),
        [
            "--homedir",
            "/tmp",
            "--keyring",
            "/tools/yt-dlp.gpg",
            "/work/SHA2-256SUMS.sig",
            "/work/SHA2-256SUMS",
        ]
    );
    assert_eq!(gpgv.read_only[0].to, Path::new(value_of(gpgv, "--keyring")));
    let tried = &stages[5];
    assert_eq!(tried.program, Path::new("/tools/yt-dlp"));
    assert_eq!(
        arguments(tried),
        [YT_DLP_FLAGS.as_slice(), &["--version"]].concat()
    );
}

#[test]
fn the_version_before_is_kept_and_older_ones_are_removed() {
    let newest = "2026.12.20.1";
    let answers = release(NEWER, PROGRAM)
        .into_iter()
        .chain([caption()])
        .chain(release(newest, "the newest yt-dlp"))
        .chain([caption()]);
    let desk = Desk::new(answers);
    desk.reel().unwrap();
    let tools = install::tools(&desk.machine.platform);
    write(&tools.join("yt-dlp-of-mine"), "not a release", 0o644);
    desk.clock.advance(A_DAY);

    let fetched = desk.reel().unwrap();

    assert_eq!(version_used(&fetched), newest);
    assert_eq!(
        desk.held(),
        [
            "yt-dlp-2026.12.20",
            "yt-dlp-2026.12.20.1",
            "yt-dlp-of-mine",
            "yt-dlp.versions"
        ]
    );
}

#[test]
fn a_broken_version_gives_way_to_the_one_before_it() {
    let answers = release(NEWER, PROGRAM)
        .into_iter()
        .chain([caption(), caption()]);
    let desk = Desk::new(answers);
    desk.reel().unwrap();
    let tools = install::tools(&desk.machine.platform);
    write(&tools.join("yt-dlp-2026.12.20"), "cut sho", 0o755);

    assert_eq!(version_used(&desk.reel().unwrap()), PINNED);
}

#[test]
fn an_update_that_was_cut_short_does_not_stop_the_next() {
    let desk = Desk::new(release(NEWER, PROGRAM).into_iter().chain([caption()]));
    let tools = install::tools(&desk.machine.platform);
    write(&tools.join(".yt-dlp.update"), "half a prog", 0o644);

    assert_eq!(version_used(&desk.reel().unwrap()), NEWER);
}

struct InTurn {
    updating: FakeRunner,
}

impl Runner for InTurn {
    fn ready(&self) -> Result<(), Failure> {
        Ok(())
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        if arguments(stage).contains(&REEL) {
            return FakeRunner::new([caption()]).run(stage, work);
        }
        thread::sleep(Duration::from_millis(5));
        self.updating.run(stage, work)
    }
}

#[test]
fn two_runs_at_once_update_once() {
    let desk = Desk::new([]);
    let runner = InTurn {
        updating: FakeRunner::new(release(NEWER, PROGRAM)),
    };

    thread::scope(|scope| {
        let fetches = [(); 2].map(|()| scope.spawn(|| desk.reel_by(&runner).unwrap()));
        for fetch in fetches {
            assert_eq!(version_used(&fetch.join().unwrap()), NEWER);
        }
    });

    assert_eq!(runner.updating.stages().len(), 6);
}

#[test]
fn a_video_takes_the_newest_release_too() {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/video");
    let answer = fs::read_to_string(fixtures.join("video.json")).unwrap();
    let captions = fs::read_to_string(fixtures.join("by-hand.json3")).unwrap();
    let read = [
        Recorded::printing(answer),
        Recorded::printing("").leaving("captions.chosen.json3", captions),
    ]
    .map(|answer| answer.reaching("www.youtube.com"));
    let desk = Desk::new(release(NEWER, PROGRAM).into_iter().chain(read));
    let work = tempfile::tempdir().unwrap();
    let machine = &desk.machine;

    let fetched = Video::new(
        &machine.platform,
        &machine.runner,
        &desk.clock,
        machine.capabilities(),
        work.path(),
    )
    .fetch(&Link::parse("https://youtu.be/-Paperboat1").unwrap())
    .unwrap();

    assert_eq!(version_used(&fetched), NEWER);
    let hosts: Vec<_> = fetched.hosts.iter().map(ToString::to_string).collect();
    assert_eq!(hosts, ["api.github.com", "github.com", "www.youtube.com"]);
}
