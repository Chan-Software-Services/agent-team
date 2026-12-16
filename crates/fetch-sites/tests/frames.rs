#![cfg(test)]

mod common;

use std::fs;
use std::io::Cursor;
use std::num::NonZeroUsize;
use std::path::Path;
use std::sync::Mutex;
use std::time::Duration;

use common::{Machine, YT_DLP_FLAGS, arguments, programs, readings, still, value_of};
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::reel::Reel;
use fetch_sites::stage::{Ending, Ran, Runner, Stage};
use serde_json::Value;
use team_clock::{Clock, FakeClock, Timestamp};
use team_fetch::contract::{HOSTILE_TEXT, HOSTILE_TITLE, MARKER};
use team_fetch::failure::{Failure, Tool};
use team_fetch::fetcher::Fetcher;
use team_fetch::link::{Host, Kind, Link};
use team_fetch::moment::{Look, Moment, Moments};
use team_fetch::record::{Fetched, Shows};
use team_model::error::Class;

const REEL: &str = "https://www.instagram.com/reel/Cinvented01/?igsh=abc";
const POST: &str = "https://www.instagram.com/p/Cinvented04/";
const PHOTO: &str = "https://www.instagram.com/p/Cinvented03/";
const START: i64 = 1_790_000_000;
const RED: [u8; 3] = [200, 30, 10];
const BLUE: [u8; 3] = [10, 40, 220];

struct Visit {
    machine: Machine,
    clock: FakeClock,
    asked: Mutex<Vec<i64>>,
}

impl Runner for Visit {
    fn ready(&self) -> Result<(), Failure> {
        self.machine.runner.ready()
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        if stage.network.is_some() {
            let at = self.clock.now().as_second() - START;
            self.asked.lock().unwrap().push(at);
        }
        self.clock.advance(Duration::from_secs(2));
        self.machine.runner.run(stage, work)
    }
}

impl Visit {
    fn new(answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self::on(Machine::whole(), answers)
    }

    fn on(machine: Machine, answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self {
            machine: Machine {
                runner: FakeRunner::new(answers),
                ..machine
            },
            clock: FakeClock::new(Timestamp::from_second(START).unwrap()),
            asked: Mutex::default(),
        }
    }

    fn look(&self, link: &str, video: usize, times: &str) -> Result<Fetched, Failure> {
        self.look_with(link, video, Look::At(Moments::parse(times).unwrap()))
    }

    fn look_with(&self, link: &str, video: usize, look: Look) -> Result<Fetched, Failure> {
        let work = tempfile::tempdir().unwrap();
        let reel = Reel::new(
            &self.machine.platform,
            self,
            &self.clock,
            self.machine.capabilities(),
            work.path(),
        );
        reel.look(
            &Link::parse(link)?,
            NonZeroUsize::new(video).unwrap(),
            &look,
        )
    }

    fn stages(&self) -> Vec<Stage> {
        self.machine.runner.stages()
    }
}

fn recorded(name: &str) -> String {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/reel");
    fs::read_to_string(fixtures.join(name)).unwrap()
}

fn answer(name: &str) -> Recorded {
    Recorded::printing(recorded(name)).reaching("www.instagram.com")
}

fn downloaded() -> Recorded {
    Recorded::printing("")
        .leaving("video", "moving pictures")
        .reaching("scontent-a.cdninstagram.com")
}

fn instagram() -> Host {
    Host::parse("www.instagram.com").unwrap()
}

fn shown(fetched: &Fetched) -> Vec<String> {
    let shown = fetched.images.iter().map(|image| image.shows.to_string());
    shown.collect()
}

fn missing(fetched: &Fetched) -> Vec<String> {
    fetched.missing.iter().map(ToString::to_string).collect()
}

fn decoded(png: &[u8]) -> (u32, u32, Vec<u8>) {
    let mut reader = png::Decoder::new(Cursor::new(png)).read_info().unwrap();
    let mut pixels = vec![0; reader.output_buffer_size().unwrap()];
    let frame = reader.next_frame(&mut pixels).unwrap();
    assert_eq!(frame.color_type, png::ColorType::Rgb);
    assert_eq!(frame.bit_depth, png::BitDepth::Eight);
    pixels.truncate(frame.buffer_size());
    (frame.width, frame.height, pixels)
}

#[test]
fn two_times_give_two_frames_each_a_png_of_its_stills_size_and_colour() {
    let visit = Visit::new([
        answer("reel.json"),
        downloaded(),
        still(4, 2, RED),
        still(3, 5, BLUE),
    ]);

    let fetched = visit.look(REEL, 1, "0:47,0:12").unwrap();

    assert_eq!(fetched.text.as_str(), "Frames at:\n0:12\n0:47");
    assert_eq!(fetched.source, "yt-dlp frames");
    assert_eq!(missing(&fetched), [""; 0]);
    assert_eq!(shown(&fetched), ["frame at 0:12", "frame at 0:47"]);
    assert_eq!(decoded(&fetched.images[0].png), (4, 2, RED.repeat(8)));
    assert_eq!(decoded(&fetched.images[1].png), (3, 5, BLUE.repeat(15)));
    assert_eq!(fetched.kind, Kind::Reel);
    assert_eq!(fetched.title.unwrap().as_str(), "Video by lantern.kitchen");
    assert_eq!(fetched.author.unwrap().as_str(), "lantern.kitchen");
    assert_eq!(fetched.published.unwrap().as_str(), "2026-09-21");
    assert_eq!(
        fetched.link.address(),
        "https://www.instagram.com/reel/Cinvented01/"
    );
    let hosts = fetched.hosts.iter().map(Host::as_str).collect::<Vec<_>>();
    assert_eq!(hosts, ["www.instagram.com", "scontent-a.cdninstagram.com"]);
    assert_eq!(fetched.tools["yt-dlp"].as_str(), "2026.12.06");

    let stages = visit.stages();
    assert_eq!(programs(&stages), ["yt-dlp", "yt-dlp", "ffmpeg", "ffmpeg"]);
    let networked = stages.iter().map(|stage| stage.network.is_some());
    assert_eq!(networked.collect::<Vec<_>>(), [true, true, false, false]);
    assert_eq!(stages[1].limit, Duration::from_secs(300));
    assert_eq!(
        arguments(&stages[1]),
        [
            YT_DLP_FLAGS.as_slice(),
            &[
                "--load-info-json",
                "-",
                "-f",
                "bv*[filesize<?250M]",
                "-S",
                "res:1080",
                "--abort-on-error",
                "--playlist-items",
                "1",
                "--max-filesize",
                "262144000",
                "--fixup",
                "never",
                "-o",
                "video",
            ],
        ]
        .concat()
    );
    let given: Value = serde_json::from_slice(&stages[1].input).unwrap();
    assert_eq!(
        given["webpage_url"],
        "https://www.instagram.com/reel/Cinvented01/"
    );
    for (stage, second) in [(&stages[2], "12"), (&stages[3], "47")] {
        assert_eq!(stage.program, Path::new("/usr/bin/ffmpeg"));
        assert_eq!(stage.limit, Duration::from_secs(60));
        assert!(stage.read_only.is_empty());
        assert_eq!(
            arguments(stage),
            [
                "-nostdin",
                "-v",
                "error",
                "-protocol_whitelist",
                "file",
                "-ss",
                second,
                "-i",
                "video",
                "-map",
                "0:v:0",
                "-frames:v",
                "1",
                "-vf",
                "scale=w='min(iw,1920)':h='min(ih,1920)':force_original_aspect_ratio=decrease",
                "-pix_fmt",
                "rgb24",
                "-c:v",
                "ppm",
                "-f",
                "image2pipe",
                "-",
            ]
        );
    }
}

#[test]
fn instagram_is_asked_for_the_answer_and_the_video_5_seconds_apart() {
    let visit = Visit::new([answer("reel.json"), downloaded(), still(1, 1, RED)]);

    visit.look(REEL, 1, "0:01").unwrap();

    assert_eq!(*visit.asked.lock().unwrap(), [0, 7]);
}

#[test]
fn a_frame_past_the_end_or_unreadable_is_named_and_the_rest_are_given() {
    let past = Recorded::printing("");
    let failed = Recorded::printing("").exiting(1).saying("Invalid data\n");
    let slow = Recorded::printing("").ending(Ending::OverTime);
    let endless = Recorded::printing("").ending(Ending::OverBytes);
    let wrong = Recorded::printing("P5\n1 1\n255\n\0");
    let visit = Visit::new([
        answer("reel.json"),
        downloaded(),
        still(2, 2, RED),
        failed,
        slow,
        endless,
        wrong,
        past,
    ]);

    let fetched = visit
        .look(REEL, 1, "0:01,0:02,0:03,0:04,0:05,2:10")
        .unwrap();

    assert_eq!(fetched.text.as_str(), "Frames at:\n0:01");
    assert_eq!(shown(&fetched), ["frame at 0:01"]);
    assert_eq!(
        missing(&fetched),
        [
            "no frame at 0:02: it could not be read",
            "no frame at 0:03: it could not be read",
            "no frame at 0:04: it could not be read",
            "no frame at 0:05: it could not be read",
            "no frame at 2:10: the video ends before it",
        ]
    );
    assert!(fetched.missing.iter().all(|part| part.name() == "frame"));
}

#[test]
fn a_look_with_no_frame_had_fails_by_why() {
    let past = || Recorded::printing("");
    let failed = || Recorded::printing("").exiting(1);
    let looks: [(Vec<Recorded>, Failure, Class); 3] = [
        (vec![past(), past()], Failure::PastTheEnd, Class::Refused),
        (
            vec![failed(), failed()],
            Failure::NoFrame,
            Class::Unavailable,
        ),
        (vec![past(), failed()], Failure::NoFrame, Class::Unavailable),
    ];
    for (stills, why, class) in looks {
        let answers = [answer("reel.json"), downloaded()]
            .into_iter()
            .chain(stills);
        let visit = Visit::new(answers);

        let failure = visit.look(REEL, 1, "2:10,3:00").unwrap_err();

        assert_eq!(failure, why);
        assert_eq!(failure.reason().class(), class);
        assert_eq!(visit.stages().len(), 4);
    }
    assert_eq!(
        Failure::PastTheEnd.to_string(),
        "the video ends before every time asked for"
    );
    assert_eq!(
        Failure::NoFrame.to_string(),
        "no frame could be read from this video"
    );
}

#[test]
fn a_still_is_read_only_from_the_exact_header_and_length() {
    let pixels = |count: usize| vec![7; count];
    let ppm = |header: &str, pixels: Vec<u8>| [header.as_bytes().to_vec(), pixels].concat();
    let unread = [
        ppm("P5\n2 2\n255\n", pixels(4)),
        ppm("P3\n2 2\n255\n", pixels(12)),
        ppm("P6\n0 2\n255\n", Vec::new()),
        ppm("P6\n2 0\n255\n", Vec::new()),
        ppm("P6\n1921 1\n255\n", pixels(1921 * 3)),
        ppm("P6\n1 1921\n255\n", pixels(1921 * 3)),
        ppm("P6\n2 2\n255\n", pixels(11)),
        ppm("P6\n2 2\n255\n", pixels(13)),
        ppm("P6\n2 2\n65535\n", pixels(24)),
        ppm("P6\n2 2\n15\n", pixels(12)),
        ppm("P6\n02 2\n255\n", pixels(12)),
        ppm("P6\n2  2\n255\n", pixels(12)),
        ppm("P6 2 2 255\n", pixels(12)),
        ppm("P6\n# a comment\n2 2\n255\n", pixels(12)),
        ppm("P6\n2 2\n255 ", pixels(12)),
        ppm("P6\n4294967295 4294967295\n255\n", pixels(12)),
        ppm("P6\n2 2\n255\n", Vec::new()),
        ppm("P6\n2", Vec::new()),
    ];
    for output in unread {
        let visit = Visit::new([
            answer("reel.json"),
            downloaded(),
            Recorded::printing(output.clone()),
            still(1920, 1, RED),
        ]);

        let fetched = visit.look(REEL, 1, "0:01,0:02").unwrap();

        let header = String::from_utf8_lossy(&output[..output.len().min(24)]).into_owned();
        assert_eq!(
            missing(&fetched),
            ["no frame at 0:01: it could not be read"],
            "{header:?}"
        );
        assert_eq!(shown(&fetched), ["frame at 0:02"], "{header:?}");
        assert_eq!(decoded(&fetched.images[0].png).0, 1920);
    }
}

#[test]
fn the_video_asked_for_is_counted_as_the_transcripts_heading_counts_it() {
    let visit = Visit::new([answer("several.json"), downloaded(), still(1, 1, RED)]);

    visit.look(POST, 2, "0:01").unwrap();

    let stages = visit.stages();
    assert_eq!(value_of(&stages[1], "--playlist-items"), "3");
    let given: Value = serde_json::from_slice(&stages[1].input).unwrap();
    assert_eq!(given["duration"], 20.0);
}

#[test]
fn a_video_that_is_not_there_is_refused_before_it_is_asked_for() {
    let looks = [
        (
            REEL,
            "reel.json",
            2,
            "this link has one video, so there is no video 2",
        ),
        (
            POST,
            "several.json",
            3,
            "this link has 2 videos, so there is no video 3",
        ),
        (PHOTO, "photo.json", 1, "this link has no video to look at"),
    ];
    for (link, name, video, words) in looks {
        let visit = Visit::new([answer(name)]);

        let failure = visit.look(link, video, "0:01").unwrap_err();

        assert_eq!(failure.to_string(), words);
        assert_eq!(failure.reason().class(), Class::Refused);
        assert_eq!(programs(&visit.stages()), ["yt-dlp"]);
    }
}

#[test]
fn a_video_that_cannot_be_had_fails_as_its_download_did() {
    let host = instagram;
    let failing = |errors: &str| Recorded::printing("").exiting(1).saying(errors);
    let downloads = [
        (
            failing(
                "ERROR: [Instagram] Cinvented01: Requested content is not available, rate-limit reached\n",
            ),
            Failure::RateLimit { host: host() },
        ),
        (
            failing(
                "ERROR: [Instagram] Cinvented01: Main webpage is locked behind the login page\nERROR: Use --cookies\n",
            ),
            Failure::LoginWall { host: host() },
        ),
        (
            Recorded::printing("").ending(Ending::OverTime),
            Failure::TookTooLong {
                host: host(),
                seconds: 300,
            },
        ),
        (
            failing("ERROR: unable to download video data: HTTP Error 404\n"),
            Failure::NoUsableAnswer {
                host: host(),
                tool: "yt-dlp",
                code: 1,
            },
        ),
        (
            Recorded::printing(""),
            Failure::NoUsableAnswer {
                host: host(),
                tool: "yt-dlp",
                code: 0,
            },
        ),
        (
            Recorded::printing("").leaving_length("video", 250 * 1024 * 1024 + 1),
            Failure::NoUsableAnswer {
                host: host(),
                tool: "yt-dlp",
                code: 0,
            },
        ),
    ];
    for (download, why) in downloads {
        let visit = Visit::new([answer("reel.json"), download]);

        assert_eq!(visit.look(REEL, 1, "0:01").unwrap_err(), why);
        assert_eq!(programs(&visit.stages()), ["yt-dlp", "yt-dlp"]);
    }
}

#[test]
fn without_ffmpeg_the_failure_names_it_and_nothing_is_asked() {
    let visit = Visit::on(Machine::without(&["system/ffmpeg"]), []);

    let failure = visit.look(REEL, 1, "0:01").unwrap_err();

    assert_eq!(
        failure,
        Failure::MissingTool {
            kind: Kind::Reel,
            tool: Tool {
                name: "ffmpeg",
                installable: false,
            },
        }
    );
    assert_eq!(failure.reason().class(), Class::Unavailable);
    assert_eq!(visit.stages(), []);
}

#[test]
fn without_the_speech_tools_but_ffmpeg_frames_are_still_had() {
    let visit = Visit::on(
        Machine::without(&["system/ffprobe"]),
        [answer("reel.json"), downloaded(), still(1, 1, RED)],
    );

    assert_eq!(visit.look(REEL, 1, "0:01").unwrap().images.len(), 1);
}

#[test]
fn no_word_of_the_sites_is_in_a_stages_arguments() {
    let mut hostile: Value = serde_json::from_str(&recorded("reel.json")).unwrap();
    for name in ["title", "channel", "uploader", "id", "description"] {
        hostile[name] = HOSTILE_TITLE.into();
    }
    hostile["formats"][0]["format_id"] = HOSTILE_TEXT.into();
    hostile["formats"][0]["url"] = format!("https://scontent-a.cdninstagram.com/{MARKER}").into();
    let visit = Visit::new([
        Recorded::printing(hostile.to_string()).reaching("www.instagram.com"),
        downloaded(),
        still(1, 1, RED),
    ]);

    let fetched = visit.look(REEL, 1, "0:01").unwrap();

    assert_eq!(fetched.images.len(), 1);
    for stage in visit.stages() {
        for argument in arguments(&stage) {
            assert!(!argument.contains(MARKER), "{argument:?}");
        }
    }
}

#[test]
fn each_image_shows_its_moment() {
    let visit = Visit::new([answer("reel.json"), downloaded(), still(1, 1, RED)]);

    let fetched = visit.look(REEL, 1, "1:04:30").unwrap();

    assert_eq!(
        fetched.images[0].shows,
        Shows::At(Moment::from_second(3870))
    );
    assert_eq!(value_of(&visit.stages()[2], "-ss"), "3870");
}

fn changed(changes: &[(u64, &str)]) -> Result<Fetched, Failure> {
    Visit::new([
        answer("reel.json"),
        downloaded(),
        readings(50, "0.000000", changes),
    ])
    .look_with(REEL, 1, Look::Changes)
}

fn listed(fetched: &Fetched) -> Vec<&str> {
    let mut lines = fetched.text.as_str().lines();
    assert_eq!(lines.next(), Some("The picture changes at:"));
    lines.collect()
}

#[test]
fn the_picture_changes_at_0_00_and_the_second_after_each_change_from_a_small_copy() {
    let visit = Visit::new([
        answer("reel.json"),
        downloaded(),
        readings(50, "0.000000", &[(13, "0.013625"), (28, "0.983625")]),
    ]);

    let fetched = visit.look_with(REEL, 1, Look::Changes).unwrap();

    assert_eq!(
        fetched.text.as_str(),
        "The picture changes at:\n0:00\n0:03\n0:06"
    );
    assert_eq!(fetched.source, "yt-dlp changes");
    assert_eq!(fetched.images, []);
    assert_eq!(missing(&fetched), [""; 0]);
    assert_eq!(fetched.title.unwrap().as_str(), "Video by lantern.kitchen");
    let stages = visit.stages();
    assert_eq!(programs(&stages), ["yt-dlp", "yt-dlp", "ffmpeg"]);
    assert_eq!(value_of(&stages[1], "-f"), "bv*[filesize<?250M]");
    assert_eq!(value_of(&stages[1], "-S"), "res:360");
    assert_eq!(value_of(&stages[1], "--max-filesize"), "262144000");
    let measuring = &stages[2];
    assert_eq!(measuring.program, Path::new("/usr/bin/ffmpeg"));
    assert_eq!(measuring.limit, Duration::from_secs(300));
    assert!(measuring.network.is_none());
    assert!(measuring.read_only.is_empty());
    assert_eq!(
        arguments(measuring),
        [
            "-nostdin",
            "-v",
            "error",
            "-protocol_whitelist",
            "file",
            "-i",
            "video",
            "-map",
            "0:v:0",
            "-vf",
            "fps=5,scale=320:-2,select='gte(scene,0)',metadata=print:key=lavfi.scene_score:file=-",
            "-f",
            "null",
            "-",
        ]
    );
}

#[test]
fn a_reading_under_0_003_is_no_change_even_over_a_still_picture() {
    let fetched = changed(&[(13, "0.002999"), (28, "0.003000")]).unwrap();

    assert_eq!(listed(&fetched), ["0:00", "0:06"]);
}

#[test]
fn a_reading_under_5_times_the_median_is_no_change() {
    let visit = Visit::new([
        answer("reel.json"),
        downloaded(),
        readings(50, "0.010000", &[(13, "0.049999"), (28, "0.050000")]),
    ]);

    let fetched = visit.look_with(REEL, 1, Look::Changes).unwrap();

    assert_eq!(listed(&fetched), ["0:00", "0:06"]);
}

#[test]
fn two_changes_in_one_second_are_one_line() {
    let fetched = changed(&[(16, "0.200000"), (18, "0.004000"), (19, "0.900000")]).unwrap();

    assert_eq!(listed(&fetched), ["0:00", "0:04"]);
}

#[test]
fn a_change_is_rounded_up_to_the_next_whole_second() {
    let fetched = changed(&[(11, "0.5"), (20, "0.5"), (24, "0.5")]).unwrap();

    assert_eq!(listed(&fetched), ["0:00", "0:03", "0:05"]);
}

#[test]
fn a_change_with_no_whole_second_left_before_the_last_reading_is_left_out() {
    let fetched = changed(&[(44, "0.5"), (46, "0.5"), (49, "0.5")]).unwrap();

    assert_eq!(listed(&fetched), ["0:00", "0:09"]);
}

#[test]
fn of_41_changes_the_40_highest_are_kept_in_order_of_time() {
    let mut changes = (0..41_u64)
        .map(|second| (second * 5 + 1, "0.500000"))
        .collect::<Vec<_>>();
    changes[10].1 = "0.004000";
    changes.push((10 * 5 + 2, "0.900000"));
    changes[30].1 = "0.005000";
    let visit = Visit::new([
        answer("reel.json"),
        downloaded(),
        readings(45 * 5, "0.000000", &changes),
    ]);

    let fetched = visit.look_with(REEL, 1, Look::Changes).unwrap();

    let kept = (1..=41_u64)
        .filter(|second| *second != 31)
        .map(|second| Moment::from_second(second).to_string());
    let kept = ["0:00".to_owned()]
        .into_iter()
        .chain(kept)
        .collect::<Vec<_>>();
    assert_eq!(listed(&fetched), kept);
    assert_eq!(listed(&fetched).len(), 41);
}

#[test]
fn a_picture_that_never_changes_gives_0_00_alone() {
    let fetched = changed(&[]).unwrap();

    assert_eq!(fetched.text.as_str(), "The picture changes at:\n0:00");
}

#[test]
fn a_measuring_that_fails_runs_out_of_time_or_prints_no_reading_is_unavailable() {
    let measurings = [
        Recorded::printing("").exiting(1).saying("Invalid data\n"),
        Recorded::printing("").ending(Ending::OverTime),
        Recorded::printing("").ending(Ending::OverBytes),
        Recorded::printing(""),
        Recorded::printing("P6\n1 1\n255\n\0\0\0"),
        Recorded::printing("frame:0    pts:0       pts_time:0\n"),
        Recorded::printing("lavfi.scene_score=0.5\n"),
        Recorded::printing("frame:0    pts:0       pts_time:-1\nlavfi.scene_score=0.5\n"),
        Recorded::printing("frame:0    pts:0       pts_time:nan\nlavfi.scene_score=0.5\n"),
        Recorded::printing("frame:0    pts:0       pts_time:1\nlavfi.scene_score=inf\n"),
    ];
    for measuring in measurings {
        let visit = Visit::new([answer("reel.json"), downloaded(), measuring]);

        let failure = visit.look_with(REEL, 1, Look::Changes).unwrap_err();

        assert_eq!(failure, Failure::NoChanges);
        assert_eq!(failure.reason().class(), Class::Unavailable);
        assert_eq!(
            failure.to_string(),
            "the changes of this video's picture could not be read"
        );
        assert_eq!(programs(&visit.stages()), ["yt-dlp", "yt-dlp", "ffmpeg"]);
    }
}

#[test]
fn the_changes_of_a_posts_second_video_are_asked_for_as_its_frames_are() {
    let visit = Visit::new([answer("several.json"), downloaded(), readings(10, "0", &[])]);

    visit.look_with(POST, 2, Look::Changes).unwrap();

    assert_eq!(value_of(&visit.stages()[1], "--playlist-items"), "3");
    let failure = Visit::new([answer("several.json")])
        .look_with(POST, 3, Look::Changes)
        .unwrap_err();
    assert_eq!(
        failure.to_string(),
        "this link has 2 videos, so there is no video 3"
    );
}

#[test]
fn without_ffmpeg_no_change_is_asked_for() {
    let visit = Visit::on(Machine::without(&["system/ffmpeg"]), []);

    let failure = visit.look_with(REEL, 1, Look::Changes).unwrap_err();

    assert!(
        matches!(failure, Failure::MissingTool { tool, .. } if tool.name == "ffmpeg"),
        "{failure}"
    );
    assert_eq!(visit.stages(), []);
}
